# Design: nin-278-cron

## Context

The hardened template installs the whole toolchain at build time and
`verify-vm.sh` checks it — but cron is asserted NOWHERE: no `cron` in
the apt list, no enable, no check, no doc. The live probe showed the
Ubuntu cloud image happens to ship `cron` installed/active/enabled
today, and audit F-14 proved only the ROOT-level daemon firing
(`run-parts /etc/cron.hourly`) — the user-level path OpenCode will
rely on was never observed. NIN-278 closes both gaps: make it a
contract and prove the user path end-to-end.

Constraints that shaped the change:

- **Issue requirements**: cron installed + enabled + usable **without
  runtime root/sudo** (NIN-268 removes them later) + **a sample job
  actually runs (proven)**. The OpenCode job creator is explicitly
  out of scope.
- **Build-time only for the daemon** (house pattern): provisioning
  runs as root in the system stage; day-2 crontab operations must be
  pure user-level.
- **NIN-273 proxy path**: system stage runs converge first, then apt
  on that path — `cron` joins the existing apt list (signed Ubuntu
  repos, no new outbound host).
- **No auto-detect (D-005, Decision 2026-12-02)**: nothing may probe a
  port to decide state; the proxy port comes only from the marker
  written by `--proxy`.
- **Shared machine state**: proof must use a disposable VM with
  `--proxy 9999` (marker stays `present`/`9999`); `for-verify` and
  the 7890/9999 fixtures are untouchable; no absent-flag tests this
  cycle.
- The template is flag-rendered: the edit must not disturb the two sed
  renders, and both forms must pass `limactl template validate`.

## Decision: make it a template contract (apt list + `enable --now` + self-verify)

Shape: `cron` joins the system-stage apt install list, and a dedicated
NIN-278 block right after the fail-fast `command -v` checks runs
`systemctl enable --now cron` followed by `command -v crontab`,
`systemctl is-active cron`, `systemctl is-enabled cron`.

- **Why assert what the image already does**: the probe proved the
  image ships cron today — but nothing in the repo fails if a future
  base image stops shipping it (image luck ≠ contract; the same
  reasoning NIN-276/277 applied to `gh`/`linear`). The self-verify
  lines make provisioning fail loud if the daemon is not actually
  usable, which is exactly what "installed and enabled" must mean for
  the acceptance criteria.
- **Why `enable --now`**: covers both directions in one idempotent
  call — disabled → enabled (boot persistence) and not-running →
  running now. On the current image it is a converging no-op
  (already enabled+active). The subsequent `is-active`/`is-enabled`
  asserts converge succeeded (they exit non-zero otherwise, and the
  stage runs under `set -e`).
- **Why in the system stage**: root is required to install the package
  and enable a system unit — and it happens ONCE at build time, which
  is precisely what keeps runtime free of sudo/root (NIN-268-ready).
  The user stage stays untouched (npm/pip only).
- **Why after the `command -v` fail-fast block**: core services first,
  feature installs (nine-gh, linear-cli) after — the block is
  self-contained and provably harmless on re-provision (every boot).

## Decision: user-level crontab is THE path — provisioning never touches it

Day-2 job management is `crontab -e` / `crontab -l` / `crontab -r` as
the unprivileged guest user (`lima`). With the daemon running (the
build-time contract above), these need **zero sudo/root** — `crontab`
only needs write access to the user's own crontab spool entry
(`/var/spool/cron/crontabs/lima`, handled by setgid `crontab`), not
root. That is the exact path OpenCode will use later, and it survives
NIN-268 removing runtime sudo and root.

- Provisioning **never installs, edits or removes any user crontab** —
  the sample job in the proof is installed and removed by the guest
  user itself, demonstrating the runtime contract rather than a
  build-time artifact.
- `verify-vm.sh` therefore stays side-effect free: its cron checks are
  read-only (`command -v crontab`, daemon active+enabled) and it never
  runs `crontab -e/-r`.

## Decision: NO proxy injection into cron — document + prove the nuance instead

**Plan-time hypothesis — REFUTED by the proof (kept here so nobody
re-derives it wrong)**: the first draft of this design assumed cron
jobs get only a minimal environment and never see `/etc/environment`
(cron doesn't run login shells, so `/etc/profile.d/*` is out), hence
jobs would go direct in marker=present state. The fired-job experiment
proved the opposite — exactly why the issue demands proving, not
inferring.

**Proven mechanism (nin278-test, 2026-12-02)**: Debian/Ubuntu cron
opens a **PAM session for every job** — `/etc/pam.d/cron` contains
`session required pam_env.so`, the journal shows
`pam_unix(cron:session): session opened for user lima(uid=502)` per
firing, and `pam_env` reads `/etc/environment`, which is the carrier
NIN-273's converge writes the marker-driven proxy block into.
`/etc/profile.d/*` remains login-shell-only (cron never sources it).
Observed from an actually-fired job:

- `proxy_vars=6` — the exact NIN-273 set
  (`http_proxy/https_proxy/HTTP_PROXY/HTTPS_PROXY/no_proxy/NO_PROXY`,
  port 9999) inherited from `/etc/environment`;
- `env_inherited=200` — curl honours those vars, so the job's
  outbound HTTP egressed via the proxy automatically;
- `forced_direct=200` — with the vars stripped the job still reached
  the internet directly (guest NAT; audit F-24: egress is advisory,
  not enforced) — inheriting the env is what keeps policy;
- `explicit_proxy=200` — an explicit `-x http://127.0.0.1:9999` works
  from cron as well.

Consequences:

- marker=present → cron jobs egress via the proxy **by inheritance**
  (stock PAM path, not our injection); marker=absent → converge has
  removed the block → jobs go direct (mechanism-level inference from
  the same path, NOT re-tested this cycle — absent tests were out of
  scope).
- The template still injects NOTHING into cron: no crontab edits, no
  cron-service env, no probing. The port inside the inherited env
  comes from the marker via the EXISTING NIN-273 converge (port only
  from `--proxy`, D-005). Job authors may additionally pin the proxy
  explicitly in the crontab (documented pattern).

Scope reasoning against the acceptance criteria:

- The criteria demand only "a sample job actually runs (proven)" — a
  log-appending job satisfies that outright.
- Bolting auto-injected `http_proxy` onto cron would be a NEW
  auto-derivation surface next to D-005 and is unnecessary (the
  inheritance already carries the marker state). Rejected.
- What WAS in scope and is done: one **bounded fired-job experiment**
  (the four numbers above) + a docs note (guides/03) telling future
  job authors what cron's env actually contains and how to pin the
  proxy explicitly.

This keeps "cron works" and "proxy policy" as separate, honest facts:
the template guarantees the daemon + user path; the inherited env is
NIN-273's existing contract; the job author owns the job's content
and may override its egress.

## Alternatives rejected

- **Do nothing (image already ships cron)**: rejected — image luck is
  not a contract; no verify check would ever catch a base-image
  regression, and the user-level path stays unproven (F-14).
- **`systemctl enable` without `--now` + separate start**: rejected —
  two calls where one idempotent `enable --now` converges both state
  directions.
- **Systemd user timers instead of cron**: rejected — the issue says
  cron explicitly; user timers additionally need `loginctl enable-
  lingering` (root) to run without a session, i.e. MORE root at build
  time, and would not satisfy "cron".
- **Installing/keeping a sample crontab at build time**: rejected —
  it would make "a job exists" a build artifact instead of proving the
  runtime user path, and pollute every VM with a fake job.
- **Injecting proxy env into cron (marker-driven wrapper / PAM
  `user_readenv` / editing the crontab env)**: rejected — see decision
  above (scope + no-auto-detect).
- **Renumbering or restructure of verify-vm sections**: rejected —
  same reasoning as NIN-274/276/277/279; only §1 gains lines (34 → 36).

## Proof plan (`principle-prove-it-works`)

1. Static: `bash -n` on `verify-vm.sh` AND on the embedded provision
   scripts extracted from the template; `limactl template validate`
   rc=0 on BOTH renders produced with `create-vm.sh`'s exact sed
   commands (present → `9999`, absent → block deleted); grep showing
   no port probing / auto-detect / cron proxy-injection added.
2. `bash scripts/create-vm.sh nin278-test --proxy 9999` (log
   `/tmp/nin278-create.log`) — marker stays `present`/`9999`.
3. Inside the VM, as the **unprivileged guest user**, exact commands
   for every acceptance criterion: `command -v crontab` + package
   present (`dpkg -l cron`), `systemctl is-active cron` → `active`,
   `systemctl is-enabled cron` → `enabled`, `id` proving non-root;
   `crontab -l` empty → install `* * * * * date >> /tmp/…log` (no
   sudo anywhere) → `crontab -l` shows it → **bounded poll** (≤ ~70 s)
   until the log line appears → `crontab -r` → `crontab -l` reports no
   crontab → log file removed.
4. Fired-job proxy experiment (same minute window): the job reports
   `env | grep -c proxy` (plan expected 0 — the proof instead found 6,
   via PAM `pam_env` → `/etc/environment`: hypothesis refuted, recorded
   in the decision above), the inherited-env HTTP code, the code with
   the proxy vars STRIPPED (true direct), and the code with an explicit
   `-x http://127.0.0.1:9999` — three egress paths from one fired job.
5. `bash scripts/verify-vm.sh nin278-test` → 0 failed; exact RESULT
   line recorded (expected 36 = old 34 + 2 — honest count).
6. Idempotency spot-check: re-run the NIN-278 block logic on the built
   VM (`systemctl enable --now cron` + self-verify again) — no errors,
   converging no-op.
7. Cleanup: crontab already removed in step 3;
   `limactl stop nin278-test && limactl delete nin278-test`; final
   shared state: marker `present` + `port=9999`, fixtures 7890/9999
   alive, `for-verify` Running with `proxy.sh status for-verify` rc=0,
   `nin273-proof` Running.
