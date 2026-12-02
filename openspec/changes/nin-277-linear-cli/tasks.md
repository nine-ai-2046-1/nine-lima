# Tasks: nin-277-linear-cli

## 1. Template (`templates/hardened.yaml`)

- [x] 1.1 New NIN-277 system-stage block (after the ngh block): clone
  `https://github.com/nine-ai-2046-1/linear-cli` → `/opt/linear-cli`
  once (origin check fail-loud, refuse pre-existing non-git path, 3×
  retry with partial cleanup, bounded transfer,
  `GIT_TERMINAL_PROMPT=0`), inheriting the NIN-276 block's
  marker-driven proxy env (**no auto-detect**).
- [x] 1.2 Idempotent `safe.directory /opt/linear-cli`; `npm ci
  --no-audit --no-fund --include=dev` only when `node_modules` absent
  (3× retry, fail loud); `npm run build` (local tsc);
  `ln -sfn /opt/linear-cli/dist/bin/linear.js /usr/local/bin/linear`
  (symlink — relative ESM imports); self-verify `command -v linear` +
  `linear --version` (auth-independent).
- [x] 1.3 Update the header claim; do NOT touch the
  `__NIN273_PROXY_PORT__` placeholder or the
  `# NIN273-PORTFORWARDS-START/END` markers.

## 2. Verification (`scripts/verify-vm.sh`)

- [x] 2.1 §1 gains `check_cmd linear` (`linear --version`,
  unauthenticated) and `check_cmd linear-cli` (clone origin) — 32 → 34
  checks; all other checks and section numbering untouched.

## 3. Documentation (minimal, truthful to the proof)

- [x] 3.1 `dev/docs/tech.md`: system-provision bullet gains
  linear-cli; stale "`linear` CLI missing in guest" line corrected.
- [x] 3.2 `guides/03-usage-and-workflows.md` toolchain table gains a
  `linear` row (version from the proof VM); `guides/toc.md`
  verified-tools line gains `linear`.

## 4. OpenSpec

- [x] 4.1 Change `nin-277-linear-cli`: proposal.md, design.md,
  tasks.md, `specs/config/vm-toolchain/spec.md` (ADDED delta),
  `.openspec.yaml`, README.md.
- [x] 4.2 `openspec validate nin-277-linear-cli` passes. NOT archived
  (archival only after reviewer acceptance).

## 5. Static proof

- [x] 5.1 `bash -n scripts/verify-vm.sh` AND `bash -n` on the embedded
  provision scripts extracted from the template.
- [x] 5.2 `limactl template validate` rc=0 on BOTH renders (present →
  port 9999 substituted; absent → portForwards block deleted), produced
  with `create-vm.sh`'s exact sed commands.
- [x] 5.3 Grep proof: no port probing / auto-detect added; only new
  outbound host is the issue-mandated `github.com` (npm registry
  already allowed).

## 6. Live proof on a real VM (acceptance — `principle-prove-it-works`)

- [x] 6.1 Disposable VM: `bash scripts/create-vm.sh nin277-test
  --proxy 9999` (log `/tmp/nin277-create.log`) — marker stays
  `present`/`9999`, `for-verify` untouched.
- [x] 6.2 Every acceptance criterion with exact commands + outputs:
  clone happened at build (cloud-init log evidence + `/opt/linear-cli`
  origin/log), `command -v linear` in a NON-login shell, `linear
  --version` rc=0, auth-NOT-done (`linear me --non-interactive` → rc=2
  AUTH_REQUIRED not "command not found"; `linear auth status` →
  `authenticated: false`), symlink target check.
- [x] 6.3 `bash scripts/verify-vm.sh nin277-test` → 0 failed; exact
  RESULT line recorded honestly (expected 34 = 32 + 2 new checks).
- [x] 6.4 Proxy path unbroken: guest HTTPS 200 through the proxy,
  verify §3 outbound 200, isolation canaries pass.
- [x] 6.5 Idempotency spot-check: re-running the block (origin check →
  converging no-op, `node_modules` present → npm ci skipped,
  `ln -sfn` again) — no errors, no duplicates.
- [x] 6.6 Cleanup: `limactl stop nin277-test && limactl delete
  nin277-test`; final shared state: marker `present` + `port=9999`,
  fixtures 7890/9999 alive, `for-verify` Running with
  `proxy.sh status for-verify` rc=0, `nin273-proof` Running.

## 7. Close-out

- [ ] 7.1 Conventional commit + push to `origin dev/enhancement`.
- [ ] 7.2 Post `[SUCCESS]` with per-acceptance-criterion evidence;
  status → ReadyForReview. OpenSpec change NOT archived (awaiting
  reviewer).
