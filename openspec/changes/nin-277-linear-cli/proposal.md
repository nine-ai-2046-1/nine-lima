# Proposal: nin-277-linear-cli

## Why

NIN-277: "Install Linear CLI from source (auth later)" — **git clone
and install** `https://github.com/nine-ai-2046-1/linear-cli` **at build
time** so the command exists inside the VM without runtime sudo, with
every acceptance criterion proven on a real VM
(`principle-prove-it-works`). Auth is explicitly OUT of scope ("Auth
will be performed later by the OpenCode agent with the user. Installing
it is enough for this issue.").

Gap analysis against the CURRENT code (HEAD `c17595a`), verified rather
than assumed:

- **No Linear CLI anywhere**: `grep -n "linear"` across
  `templates/hardened.yaml`, `scripts/verify-vm.sh` and
  `scripts/create-vm.sh` → zero hits; `command -v linear` on the live
  `for-verify` VM → not found. Real gap on all three surfaces (template,
  verification, docs).
- **Source repo inspected** (shallow clone to /tmp on the host,
  read-only — nothing installed on the host): TypeScript/Node ESM
  package `@nineai/linear-cli`, `engines: node >=20.19.0` (guest ships
  node v24 from the same signed apt repos), `bin: { linear:
  ./dist/bin/linear.js }` with a `#!/usr/bin/env node` shebang. The
  README's install path is `npm install` + `sh
  ./scripts/install-global.sh`, where the installer runs `npm run
  build` (tsc) and `ln -sfn <root>/dist/bin/linear.js <bin_dir>/linear`
  (default `~/.local/bin`, overridable via `LINEAR_CLI_BIN_DIR`).
- **Dependencies**: all 102 `package-lock.json` entries resolve to
  `registry.npmjs.org` with sha512 `integrity` hashes — no git
  dependencies, no extra outbound hosts, no binary fetches beyond
  esbuild's platform package (same registry).
- **Auth-independent smokes identified by running them**: `linear
  --version` → rc=0 (`0.1.0`), `linear --help` → rc=0; with no
  credentials `linear me --non-interactive --json` → rc=2
  `AUTH_REQUIRED` ("No Linear authentication found in folder …") and
  `linear auth status --json` → rc=0 with `authenticated: false`. The
  version smoke proves install; the AUTH_REQUIRED failure proves auth
  is genuinely deferred (it is NOT "command not found").

## What Changes

- **`templates/hardened.yaml`** (system provision only, right after the
  NIN-276 ngh block):
  - Header claim gains `linear-cli (global linear)`.
  - New NIN-277 block: clone
    `https://github.com/nine-ai-2046-1/linear-cli` → `/opt/linear-cli`
    **once** using the same fail-loud pattern as nine-gh (origin check
    fails loud on mismatch, refuse a pre-existing non-git path, 3× retry
    with partial-target cleanup, bounded-transfer guard,
    `GIT_TERMINAL_PROMPT=0`), reusing the marker-driven proxy env the
    NIN-276 block already exported in the same script run (port ONLY
    from the marker written by `--proxy` — **no auto-detect, no
    default**; `absent` → direct outbound).
  - `safe.directory /opt/linear-cli` (idempotent) so the unprivileged
    verify user can `git -C` the root-owned clone — the exact lesson
    from NIN-276 proof run #1.
  - `npm ci --no-audit --no-fund --include=dev` **only when
    `node_modules` is absent** (re-provision = converging no-op, no
    per-boot network; `--include=dev` because the build needs `tsc`),
    then `npm run build` (local tsc, no network) and `ln -sfn
    /opt/linear-cli/dist/bin/linear.js /usr/local/bin/linear` +
    self-verify `command -v linear` + `linear --version` (auth-
    independent).
  - The `__NIN273_PROXY_PORT__` placeholder and
    `# NIN273-PORTFORWARDS-START/END` markers are untouched — both
    render forms still pass `limactl template validate`.
- **`scripts/verify-vm.sh`**: §1 gains `check_cmd linear` (`linear
  --version` — the unauthenticated smoke) and `check_cmd linear-cli`
  (clone origin URL) — 32 → 34 checks with marker present. Section
  numbering unchanged.
- **Docs (minimal, truthful to the proof)**: `dev/docs/tech.md`
  system-provision bullet + the stale "`linear` CLI missing in guest"
  line; `guides/03-usage-and-workflows.md` toolchain table gains a
  `linear` row (version taken from the proof VM); `guides/toc.md`
  verified-tools line gains `linear`.
- **Proof**: disposable VM `nin277-test` built with
  `create-vm.sh --proxy 9999` — every acceptance criterion with exact
  commands/outputs (clone evidence from cloud-init output + `/opt/
  linear-cli`, non-login-shell `command -v linear`, `linear --version`
  rc=0, `linear me` → rc=2 AUTH_REQUIRED proving auth NOT done),
  `verify-vm.sh` green with the exact RESULT line, proxy path intact,
  both template renders validate.

## No Sibling Fixes

- Does **not** touch anything on existing VMs (`for-verify`,
  `nin273-proof` are live; the proof is about NEW VMs).
- Does not touch the proxy marker/relay/fixtures, `create-vm.sh`
  render seds, section numbering, isolation posture, or any other
  issue's artifacts. Outbound additions: `github.com` only — and only
  because the issue explicitly mandates `git clone` of linear-cli
  (reachable via the proven CONNECT path); `registry.npmjs.org` was
  already used (opencode/typescript npm installs).
- Auth: **nothing here authenticates**. No credentials are created,
  stored or requested; `linear me`/`linear auth whoami` failing with
  `AUTH_REQUIRED` is the EXPECTED, proven state of this issue (deferred
  to the auth issue).
- Does not archive any OpenSpec change.

## Impact

- Affected specs: ADDED delta under `specs/config/vm-toolchain/spec.md`.
- Affected code: `templates/hardened.yaml`, `scripts/verify-vm.sh`.
- Behaviour changes worth flagging: new VMs gain `/opt/linear-cli`
  (clone + node_modules + tsc build) and global `/usr/local/bin/linear`
  (symlink into the clone); first boot clones github.com and runs
  `npm ci` once through the marker-driven proxy path; re-provisioning
  converges without network for the clone/deps (skip when present,
  local rebuild + re-link only); `verify-vm.sh` runs 2 more checks
  (32 → 34 with marker present — recorded honestly in the proof).
