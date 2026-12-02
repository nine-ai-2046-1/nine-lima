# Tasks: nin-276-git-gh-ngh

## 1. Template (`templates/hardened.yaml`)

- [x] 1.1 Add `gh` to the system-stage `apt_install()` (signed Ubuntu
  repos) + `command -v gh` in the fail-fast list.
- [x] 1.2 New NIN-276 system-stage block: marker-driven proxy env
  (present → export / absent → direct / else fail loud, **no
  auto-detect**), `GIT_TERMINAL_PROMPT=0`, clone nine-gh →
  `/opt/nine-gh` once (origin check fail-loud, refuse pre-existing
  non-git path, 3× retry with partial cleanup, bounded transfer),
  `install -m 0755` → `/usr/local/bin/ngh`, self-verify
  (`command -v ngh` + bare `ngh` usage smoke, no auth).
- [x] 1.3 Update the header claim; do NOT touch the
  `__NIN273_PROXY_PORT__` placeholder or the
  `# NIN273-PORTFORWARDS-START/END` markers.

## 2. Verification (`scripts/verify-vm.sh`)

- [x] 2.1 §1 gains `check_cmd gh`, `check_cmd ngh` (bare usage path,
  unauthenticated), `check_cmd nine-gh` (clone origin) — 29 → 32
  checks; all other checks and section numbering untouched.

## 3. Documentation (minimal, truthful to the proof)

- [x] 3.1 `dev/docs/tech.md`: system-provision bullet gains gh +
  nine-gh/ngh; stale "`ngh`/`linear` missing" gap line corrected
  (ngh landed, linear = NIN-277).
- [x] 3.2 `guides/03-usage-and-workflows.md` toolchain table: fix the
  stale GitHub CLI row (claimed `2.103.3` from "GitHub 官方 GPG 倉庫" —
  reality is the Ubuntu signed repo, version taken from the proof VM)
  and add an `ngh` row; `guides/toc.md` verified-tools line gains `ngh`.

## 4. OpenSpec

- [x] 4.1 Change `nin-276-git-gh-ngh`: proposal.md, design.md,
  tasks.md, `specs/config/vm-toolchain/spec.md` (ADDED delta),
  `.openspec.yaml`, README.md.
- [x] 4.2 `openspec validate nin-276-git-gh-ngh` passes. NOT archived
  (archival only after reviewer acceptance).

## 5. Static proof

- [x] 5.1 `bash -n scripts/verify-vm.sh` AND `bash -n` on all four
  embedded provision scripts extracted from the template.
- [x] 5.2 `limactl template validate` rc=0 on BOTH renders (present →
  port 9999 substituted; absent → portForwards block deleted), produced
  with `create-vm.sh`'s exact sed commands.
- [x] 5.3 Grep proof: no port probing / auto-detect added; only new
  outbound host is the issue-mandated `github.com` (no
  `packages.github.com`).

## 6. Live proof on a real VM (acceptance — `principle-prove-it-works`)

- [x] 6.1 Disposable VM: `bash scripts/create-vm.sh nin276-test
  --proxy 9999` (log `/tmp/nin276-create.log`) — marker stays
  `present`/`9999`, `for-verify` untouched.
- [x] 6.2 Every acceptance criterion with exact commands + outputs:
  `git --version`; `gh --version` (no auth); nine-gh clone evidence
  (`test -d /opt/nine-gh/.git`, `remote -v`, `log -1 --oneline`, `ls`);
  `ngh` on PATH from a NON-LOGIN shell (`command -v ngh`), `test -x`,
  bare `ngh` usage invocation (exit 0, unauthenticated); gh-delegation
  explicitly deferred to the auth issue (no credentials in this issue).
- [x] 6.3 `bash scripts/verify-vm.sh nin276-test` → 0 failed; exact
  RESULT line recorded honestly (expected 32 = 29 + 3 new checks).
- [x] 6.4 Proxy path unbroken: guest HTTPS 200 through the proxy,
  verify §3 outbound 200, isolation canaries pass.
- [x] 6.5 Idempotency spot-check: re-running the clone block (origin
  check → converging no-op) and `install -m 0755` again — no errors,
  no duplicates.
- [x] 6.6 Cleanup: `limactl stop nin276-test && limactl delete
  nin276-test`; final shared state: marker `present` + `port=9999`,
  fixtures 7890/9999 alive, `for-verify` Running with
  `proxy.sh status for-verify` rc=0, `nin273-proof` Running.

## 7. Close-out

- [ ] 7.1 Conventional commit + push to `origin dev/enhancement`.
- [ ] 7.2 Post `[SUCCESS]` with per-acceptance-criterion evidence;
  status → ReadyForReview. OpenSpec change NOT archived (awaiting
  reviewer).
