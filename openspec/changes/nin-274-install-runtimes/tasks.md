# Tasks: nin-274-install-runtimes

## 1. Template (`templates/hardened.yaml`)

- [x] 1.1 Add `rustc cargo rustfmt rust-clippy` to the system-stage
  `apt_install()` (signed Ubuntu repos) + fail-fast `command -v cargo`
  and `command -v rustc`.
- [x] 1.2 Add `typescript` to the build-time user-stage
  `npm install -g @opencode/cli typescript` + `tsc --version`
  self-verify next to `opencode --version`.
- [x] 1.3 Update the header claim; do NOT touch the
  `__NIN273_PROXY_PORT__` placeholder or the
  `# NIN273-PORTFORWARDS-START/END` markers.

## 2. Verification (`scripts/verify-vm.sh`)

- [x] 2.1 §1 gains `check_cmd tsc`, `check_cmd cargo`,
  `check_cmd rustc` (7 → 10 toolchain checks); all other checks and
  section numbering untouched.

## 3. Documentation (minimal, truthful to the proof)

- [x] 3.1 `dev/docs/tech.md`: system-provision bullet gains
  rustc/cargo/rustfmt/clippy; user-provision bullet gains `typescript`.
- [x] 3.2 `guides/03-usage-and-workflows.md` toolchain table: correct
  the Rust rows (claimed "Rustup 1.99.1" — reality is the apt
  version I prove) and add a TypeScript row; `guides/toc.md` version
  line adjusted to match.

## 4. OpenSpec

- [x] 4.1 Change `nin-274-install-runtimes`: proposal.md, design.md,
  tasks.md, `specs/config/vm-toolchain/spec.md` (ADDED delta),
  `.openspec.yaml`, README.md.
- [x] 4.2 `openspec validate nin-274-install-runtimes` passes. NOT
  archived (archival only after reviewer acceptance).

## 5. Static proof

- [x] 5.1 `bash -n scripts/verify-vm.sh` (only changed `.sh`).
- [x] 5.2 `limactl template validate` rc=0 on BOTH renders (present →
  port 9999 substituted; absent → portForwards block deleted), produced
  with `create-vm.sh`'s exact sed commands.
- [x] 5.3 Grep proof: no port probing / auto-detect added; the diff
  introduces no new outbound host (apt repos + registry.npmjs.org only).

## 6. Live proof on a real VM (acceptance — `principle-prove-it-works`)

- [x] 6.1 Disposable VM: `bash scripts/create-vm.sh nin274-test
  --proxy 9999` (log `/tmp/nin274-create.log`) — marker stays
  `present`/`9999`, `for-verify` untouched.
- [x] 6.2 Every acceptance criterion with exact commands + outputs,
  non-root (guest user `lima`, uid 502): `python3 --version` (+smoke), `node -v`,
  `npm -v`, `npx --version`, `tsc --version` (+TS compile smoke),
  `cargo --version`, `rustc --version` (+`cargo new`/`build`
  hello-world in `/tmp`, cleaned up).
- [x] 6.3 `bash scripts/verify-vm.sh nin274-test` → 0 failed; exact
  RESULT line recorded honestly (expected 29 = 26 + 3 new checks).
- [x] 6.4 Proxy path unbroken: guest HTTP 200 through the proxy,
  verify §3 outbound 200, isolation canaries pass.
- [x] 6.5 Idempotency spot-check: re-running the package installs
  (`apt-get install` again / `npm -g` again) is a no-op — no errors, no
  duplicates.
- [x] 6.6 Cleanup: `limactl stop nin274-test && limactl delete
  nin274-test`; final shared state: marker `present` + `port=9999`,
  fixtures 7890/9999 alive, `for-verify` Running with
  `proxy.sh status for-verify` rc=0, `nin273-proof` Running.

## 7. Close-out

- [x] 7.1 Conventional commit + push to `origin dev/enhancement`.
- [x] 7.2 Post `[SUCCESS]` with per-acceptance-criterion evidence;
  status → ReadyForReview. OpenSpec change NOT archived (awaiting
  reviewer).
