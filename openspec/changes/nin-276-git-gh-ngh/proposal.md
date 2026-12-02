# Proposal: nin-276-git-gh-ngh

## Why

NIN-276: "Install git CLI, gh CLI, and nine-gh (make `ngh` executable
globally inside the VM)" **at build time** so using the tools at runtime
never needs sudo or root, with every acceptance criterion proven on a
real VM (`principle-prove-it-works`).

Gap analysis against the CURRENT code (HEAD `6c2bb64`), verified rather
than assumed:

- **git CLI — already there**: `templates/hardened.yaml` system
  provision installs `git` in `apt_install()`; `verify-vm.sh` §1
  already checks `git --version` (live on `nin273-proof`:
  `git version 2.55.0`). No install gap; proof only.
- **gh CLI — missing**: no `gh` anywhere in the template or verify.
  Checked the actual repos on `nin273-proof` (`apt-cache policy gh`,
  `apt-cache madison gh`, `apt-get -s install gh`): Ubuntu 26.10
  `stonking/universe` on archive.ubuntu.com carries **`gh 2.46.0-4`**
  (1 new package, 7.6 MB download / 34.5 MB installed, no extra
  dependencies). Installed via the existing `apt_install()` — the
  proven converge→apt proxy path, GPG-signed repo (satisfies the
  NIN-279 integrity-pin policy), **zero new outbound hosts**.
  Rejected: GitHub's `packages.github.com` apt source — a new outbound
  host plus keyring setup, strictly worse than the signed repo we
  already trust for every other package.
- **nine-gh clone + global `ngh` — missing entirely**: no clone, no
  `ngh` reference anywhere (only a "ngh missing" note in
  `dev/docs/tech.md`). Verified `https://github.com/nine-ai-2046-1/nine-gh`
  is publicly cloneable (HEAD `f8bd042`); the repo contains a single
  `ngh` bash script — a wrapper that delegates argv to `gh` (with
  `GH_TOKEN`) plus auth/credential-binding helpers. Built at build time
  in the `mode: system` stage (root): clone to `/opt/nine-gh`, then
  `install -m 0755` to `/usr/local/bin/ngh`.

## What Changes

- **`templates/hardened.yaml`** (system provision only):
  - `apt_install()` gains `gh` (same signed repos, same retry loop);
    fail-fast list gains `command -v gh`.
  - New NIN-276 block after the fail-fast list: marker-driven proxy
    env (same contract as converge — port ONLY from the marker, **no
    auto-detect**; `present` → export, `absent` → direct, anything
    else → fail loud), `GIT_TERMINAL_PROMPT=0`, clone
    `https://github.com/nine-ai-2046-1/nine-gh` → `/opt/nine-gh`
    **once** (skip when `.git` exists after an origin check that fails
    loud on mismatch; refuse to touch a pre-existing non-git path;
    3× retry with partial-target cleanup and a bounded-transfer guard),
    a system-level `safe.directory /opt/nine-gh` exception (idempotent —
    proof run #1 showed git's ownership guard blocking the unprivileged
    user from the root-owned clone),
    `install -m 0755 /opt/nine-gh/ngh /usr/local/bin/ngh`
    (re-converging each boot), self-verify (`command -v ngh` + bare
    `ngh` usage smoke — needs no gh auth).
  - Header claim updated. The `__NIN273_PROXY_PORT__` placeholder and
    `# NIN273-PORTFORWARDS-START/END` markers are untouched — both
    render forms still pass `limactl template validate`.
- **`scripts/verify-vm.sh`**: §1 gains `check_cmd gh`, `check_cmd
  ngh` (bare invocation = usage path, unauthenticated), `check_cmd
  nine-gh` (clone origin URL) — 29 → 32 checks with marker present.
  Section numbering unchanged.
- **Docs (minimal, truthful to the proof)**: `dev/docs/tech.md`
  system-provision bullet + the stale "`ngh`/`linear` CLI missing" gap
  line; `guides/03-usage-and-workflows.md` toolchain table — **fixes
  the stale GitHub CLI row** (claims `2.103.3` from "GitHub 官方 GPG
  倉庫"; reality is the Ubuntu signed repo — corrected to the version
  the proof VM actually prints) and adds an `ngh` row; `guides/toc.md`
  verified-tools line gains `ngh`.
- **Proof**: disposable VM `nin276-test` built with
  `create-vm.sh --proxy 9999` — every acceptance criterion with exact
  commands/outputs (including `git -C /opt/nine-gh log -1`, a
  non-login-shell `command -v ngh`, and the unauthenticated bare `ngh`
  usage run), `verify-vm.sh` green with the exact RESULT line, proxy
  path intact, both template renders validate.

## No Sibling Fixes

- Does **not** uninstall or change anything on existing VMs
  (`for-verify`, `nin273-proof` are live; the proof is about NEW VMs).
- Does not touch the proxy marker/relay/fixtures, `create-vm.sh`
  render seds, section numbering, isolation posture, or any other
  issue's artifacts. Outbound additions: `gh` rides the existing apt
  repos; the ONLY new outbound host is `github.com` — and only because
  the issue explicitly mandates `git clone` of nine-gh (reachable via
  the proven CONNECT path). No `packages.github.com`.
- Auth: `ngh`'s actual gh delegation (`ngh --version`,
  `ngh auth whoami`, …) requires a logged-in `gh` account — **nothing
  in this issue authenticates**; only the auth-independent usage path
  is proven here (deferred to the auth issue).
- Does not archive any OpenSpec change.

## Impact

- Affected specs: ADDED delta under `specs/config/vm-toolchain/spec.md`.
- Affected code: `templates/hardened.yaml`, `scripts/verify-vm.sh`.
- Behaviour changes worth flagging: new VMs gain `gh` (apt, ~35 MB) and
  `/opt/nine-gh` + global `/usr/local/bin/ngh`; first boot clones
  github.com once through the marker-driven proxy path; re-provisioning
  is a converging no-op (clone skipped, binary re-copied);
  `verify-vm.sh` runs 3 more checks (29 → 32 with marker present —
  recorded honestly in the proof).
