# Tasks: nin-278-cron

## 1. Template (`templates/hardened.yaml`)

- [x] 1.1 `cron` joins the system-stage apt install list (same signed
  Ubuntu repos — no new outbound host).
- [x] 1.2 New NIN-278 block after the fail-fast `command -v` checks:
  `systemctl enable --now cron` + self-verify `command -v crontab`,
  `systemctl is-active cron`, `systemctl is-enabled cron` (idempotent,
  fail loud; provisioning never touches any user crontab).
- [x] 1.3 Do NOT touch the `__NIN273_PROXY_PORT__` placeholder or the
  `# NIN273-PORTFORWARDS-START/END` markers; no proxy injection into
  cron, no auto-detect.

## 2. Verification (`scripts/verify-vm.sh`)

- [x] 2.1 §1 gains `check_cmd crontab` and `check_cmd cron-daemon`
  (active + enabled) — 34 → 36 checks; read-only (verify never
  installs a crontab); all other checks and section numbering
  untouched.

## 3. Documentation (minimal, truthful to the proof)

- [x] 3.1 `dev/docs/tech.md`: system-provision bullet gains cron
  (install + enable + self-verify) and the last-updated line.
- [x] 3.2 Guides note (cron, `guides/03-usage-and-workflows.md` §5 +
  `guides/toc.md`): how OpenCode/user adds jobs later (`crontab
  -e`/`-l`/`-r` as the guest user, NO sudo), and the PROVEN
  proxy-env-in-cron nuance (per-job PAM session → `pam_env` reads
  `/etc/environment` → jobs inherit the marker's 6 proxy vars;
  direct and explicit `-x` both work; port only from the marker, no
  auto-detect).

## 4. OpenSpec

- [x] 4.1 Change `nin-278-cron`: proposal.md, design.md, tasks.md,
  `specs/config/vm-toolchain/spec.md` (ADDED delta), `.openspec.yaml`,
  README.md.
- [x] 4.2 `openspec validate nin-278-cron` passes. NOT archived
  (archival only after reviewer acceptance).

## 5. Static proof

- [x] 5.1 `bash -n scripts/verify-vm.sh` AND `bash -n` on the embedded
  provision scripts extracted from the template (4/4 blocks OK).
- [x] 5.2 `limactl template validate` rc=0 on BOTH renders (present →
  port 9999 substituted; absent → portForwards block deleted), produced
  with `create-vm.sh`'s exact sed commands.
- [x] 5.3 Grep proof: no port probing / auto-detect / cron
  proxy-injection added; no new outbound host at build time.

## 6. Live proof on a real VM (acceptance — `principle-prove-it-works`)

- [x] 6.1 Disposable VM: `bash scripts/create-vm.sh nin278-test
  --proxy 9999` (log `/tmp/nin278-create.log`, rc=0) — marker stays
  `present`/`9999`, `for-verify` untouched.
- [x] 6.2 Cron installed + enabled: `command -v crontab` →
  `/usr/bin/crontab`, `dpkg -l cron` → `ii cron 3.0pl1-209ubuntu1`,
  `systemctl is-active cron` → `active`, `systemctl is-enabled cron`
  → `enabled`, `id` → `uid=502(lima)` (unprivileged).
- [x] 6.3 Sample job ACTUALLY RUNS, no sudo: `crontab -l` empty
  (rc=1) → installed `* * * * * date >> /tmp/nin278-cron.log` +
  experiment line as uid 502 → `crontab -l` shows both → bounded poll
  (40 s) until the log line appeared (fired at 18:08:01 HKT; journal:
  `CRON[…]: (lima) CMD (date >> …)`) → `crontab -r` → `no crontab
  for lima` → `/tmp` log + helper script removed.
- [x] 6.4 Fired-job proxy-env experiment — **plan hypothesis refuted
  and recorded**: cron env had **6** marker proxy vars (not 0 —
  mechanism: `/etc/pam.d/cron` `session required pam_env.so` reads
  `/etc/environment`; journal shows a PAM session opened per job),
  `env_inherited=200`, `forced_direct=200` (vars stripped — egress
  advisory, F-24), `explicit_proxy=200` (explicit `-x 127.0.0.1:9999`).
  Conclusion documented in guides/03 + tech.md; no auto-detect anywhere.
- [x] 6.5 `bash scripts/verify-vm.sh nin278-test` → **`RESULT: 36
  passed, 0 failed`** (honest count: 34 + 2 new cron checks); drift
  check 0 drift.
- [x] 6.6 Idempotency spot-check: re-ran `systemctl enable --now cron`
  + self-verify on the built VM — converging no-op
  (`/usr/bin/crontab`, `active`, `enabled`), no errors.
- [x] 6.7 Cleanup + shared state: crontab removed + files deleted,
  `limactl stop nin278-test && limactl delete nin278-test`; marker
  `present` + `port=9999`, fixtures 7890/9999 alive, `for-verify`
  Running with `proxy.sh status for-verify` rc=0, `nin273-proof`
  Running.

## 7. Close-out

- [x] 7.1 Conventional commit + push to `origin dev/enhancement`.
- [x] 7.2 Post `[SUCCESS]` with per-acceptance-criterion evidence;
  status → ReadyForReview. OpenSpec change NOT archived (awaiting
  reviewer).
