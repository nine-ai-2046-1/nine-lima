# Tasks: nin-291-start-vm

## 1. Command implementation

- [x] 1.1 New `scripts/start-vm.sh`: `--help`/usage, name-first arg parse,
  `--proxy` validation character-identical to create-vm (integer 1–65535,
  7891 reserved, no default/fallback/auto-detect) running BEFORE any side
  effect; unknown option and missing-value errors.
- [x] 1.2 VM-exists check (read-only) after validation: missing VM →
  clear error pointing at `create-vm <name>`, exit 1, zero side effects
  (start ≠ create boundary).
- [x] 1.3 Start flow wrapping create-vm's proven ordering: marker
  `present <port>|absent` (flag-only) → instance `lima.yaml` portForwards
  patch (present → guestPort=N, absent → block removed) → background
  `proxy.sh ensure --wait` supervisor → `limactl start <name>` →
  supervisor lifecycle → foreground `ensure` → guest converge re-run →
  `proxy.sh sync-env`. English comments; `set -euo pipefail`.
- [x] 1.4 `bin/lima-cli`: `start-vm` subcommand (name defaults to folder
  name, `-h/--help` passthrough) + usage text (command, flags, examples).

## 2. Documentation

- [x] 2.1 `guides/02` start section → `create-vm` (first) / `start-vm`
  (every later start) as the documented way; flag contract + anti-limactl
  note (bare `limactl start` bypasses marker management).
- [x] 2.2 `guides/04` stop/start quick reference → `lima-cli start-vm`.
- [x] 2.3 `guides/05` narrow-path section → `start-vm <名> --proxy <port>`
  bullet (start command; no flag = direct + stale config cleared).
- [x] 2.4 `guides/toc.md` (file table + lima-cli example block),
  `agents/lima-cli/SKILL.md` (command table, workflow, proxy bullet,
  troubleshooting), `dev/docs/tech.md` (CLI entry + new script row,
  port source now `create-vm/start-vm --proxy`).

## 3. OpenSpec

- [x] 3.1 Change `nin-291-start-vm`: proposal.md, design.md, tasks.md,
  `specs/workflow/vm-start/spec.md` (ADDED delta), `.openspec.yaml`.
- [x] 3.2 `openspec validate nin-291-start-vm` passes. NOT archived
  (archival only after reviewer acceptance).

## 4. Static proof

- [x] 4.1 `bash -n` on `scripts/start-vm.sh` and `bin/lima-cli`.
- [x] 4.2 No-auto-detect grep proof: `start-vm.sh` contains no `nc`/`curl`
  /port-probe code — only prose mentions; the flag is the sole port source.
- [x] 4.3 Invalid `--proxy` (`abc`, `0`, `65536`, `7891`, missing value)
  + unknown option + VM-missing: each exits non-zero with a clear message,
  and marker / `limactl list` / template / instance `lima.yaml` are
  byte-identical before/after (md5 + diff evidence).

## 5. Live proof on `nin273-proof` (acceptance)

- [x] 5.1 `start-vm <name> --proxy 9999` starts a STOPPED VM (no limactl
  typed): marker `present` + `port=9999`, `proxy.sh status` rc=0, guest
  `http_proxy=http://127.0.0.1:9999`, guest `curl example.com` → 200 and
  the fixture log line count grows.
- [x] 5.2 Idempotent re-run of the same command: second run reports
  already-functional (no duplicate tunnel — `pgrep` count = 1, relay
  count = 1), marker unchanged.
- [x] 5.3 Absent run (LAST live test): `start-vm <name>` → marker
  `absent`, apt proxy file gone, `/etc/environment` proxy block gone,
  empty `http_proxy`, direct outbound 200 — then IMMEDIATELY the shared-
  state repair recipe: `marker present 9999` → `ensure for-verify` →
  `status for-verify` rc=0 → `nc 9999 && nc 7890`.
- [x] 5.4 Switch back: `start-vm <name> --proxy 9999` → marker
  `present port=9999`, tunnel functional again, guest proxy env restored,
  outbound 200 via the fixture (log grows).
- [x] 5.5 Final shared state: marker `present` + `port=9999`,
  `status for-verify` rc=0, both fixtures listening, `for-verify` never
  stopped/restarted, `nin273-proof` not destroyed.

## 6. Close-out

- [x] 6.1 Conventional commit + push to `origin dev/enhancement`.
- [x] 6.2 Post `[SUCCESS]` with per-acceptance-criterion evidence; set
  status ReadyForReview. OpenSpec change NOT archived (awaiting reviewer).
