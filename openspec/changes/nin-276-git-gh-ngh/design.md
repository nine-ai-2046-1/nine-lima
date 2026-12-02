# Design: nin-276-git-gh-ngh

## Context

The hardened template already ships `git` (`apt_install()` system
stage) and `verify-vm.sh` §1 already checks `git --version`. The real
gaps are **gh** (absent everywhere) and **nine-gh + global `ngh`**
(absent everywhere — only a "ngh missing" note in `dev/docs/tech.md`).

Constraints that shaped the change:

- **Build time only** (issue requirement): installs happen in the
  provision stages, so runtime never needs sudo/root.
- **NIN-273 proxy path**: the system stage runs converge FIRST (writes
  proxy-only apt config, waits for a functional tunnel when
  marker=present), then apt on that path with a 3× retry. Anything
  installed via apt rides the already-proven path; the git clone needs
  proxy env of its own, derived from the SAME marker (see below).
- **NIN-279 integrity-pin policy**: downloads in the creation path must
  be integrity-verified; signature-verified signed repos are the
  stronger answer (see "gh from apt" below).
- **Shared machine state**: proof must use a disposable VM with
  `--proxy 9999` (marker stays `present`/`9999`); `for-verify` and the
  7890/9999 fixtures are untouchable; no absent-flag tests this cycle.
- The template is flag-rendered (`__NIN273_PROXY_PORT__` /
  `# NIN273-PORTFORWARDS-START…END`): the edit must not disturb the two
  sed renders, and both forms must pass `limactl template validate`.

## Decision: gh from the signed Ubuntu repos (apt), not GitHub's apt repo

Add `gh` to the existing `apt_install()`. Facts (checked on
`nin273-proof`): Ubuntu 26.10 `stonking/universe` on archive.ubuntu.com
carries **`gh 2.46.0-4`** — `apt-get -s install gh` resolves to exactly
1 new package (7.6 MB download, 34.5 MB installed, no extra deps), and
the source is the same GPG-signed repo the rest of the toolchain comes
from.

Why apt wins for THIS repo:

1. **Zero new outbound hosts** — everything else (nodejs, python, rust,
   git) already comes from these repos; GitHub's `packages.github.com`
   would add a host to the first-boot allow-list for one binary.
2. **Integrity** — signed-repo verification satisfies the NIN-279
   pinning policy outright; no keyring download, no `deb [signed-by=…]`
   line to manage.
3. **Reliability through the proxy** — the converge→apt ordering and
   retry loop are the proven first-boot path; a GitHub apt source would
   need the same but from a host never used before.
4. **Runtime no-sudo** — binary lands in `/usr/bin`, on PATH for every
   user.

Rejected: GitHub's official apt repo (new outbound host + keyring
fetch, i.e. a second trust root for the same policy benefit apt
already gives); Homebrew/standalone tarball (unpinned mutable download).

## Decision: clone to `/opt/nine-gh`, install `ngh` to `/usr/local/bin`

The issue says "git clone … and make `ngh` executable globally inside
the VM". Shape chosen: **system stage (root) clones once to
`/opt/nine-gh`, then `install -m 0755 /opt/nine-gh/ngh
/usr/local/bin/ngh`**.

- **Why `/usr/local/bin` and not `~/.local/bin`**: `/usr/local/bin` is
  on the default PATH for **every** account (guest user *and* root —
  `/etc/environment` PATH + login shells), so "global" holds for all
  users with zero profile edits; `~/.local/bin` is per-user only (and
  the guest's home dir would make the wrapper root-invisible).
- **Why the system stage and not the user stage**: root can write
  `/opt` and `/usr/local/bin` directly — no `sudo` inside the script,
  no dependence on the F-08 passwordless-sudo quirk; the user stage
  stays npm/pip-only.
- **Why a copy and not a symlink**: `install -m 0755` fixes the mode
  regardless of clone umask, and `/usr/local/bin/ngh` keeps working
  even if `/opt/nine-gh` is later damaged; provision re-runs every boot
  so the copy re-converges from the clone (no-op when unchanged).
- **Why clone once and never re-fetch**: provision runs on EVERY boot.
  A `git pull` each boot would add a per-boot network failure mode and
  let an upstream commit silently change a running VM's `ngh`. Skip
  when `/opt/nine-gh/.git` exists (after an origin URL check that
  fails loud on mismatch), refuse to touch a pre-existing non-git path,
  and re-`install` the binary each boot — a re-run is a converging
  no-op. Updating `ngh` = recreate the VM (this repo's model).

## Decision: marker-driven proxy env for the clone (no auto-detect)

The clone is the first *non-apt* download in the system stage, so it
needs proxy env explicitly. The block re-reads the marker exactly like
the converge tool and the user stage do — **the port comes ONLY from
the marker written by `--proxy` on the host (Decision 2026-12-02, no
auto-detect, no default)**:

- `present` → validate the port (anti-leak, same regex as converge),
  export `http(s)_proxy`/`HTTP(S)_PROXY` + `no_proxy` for loopback;
- `absent` → export nothing (direct outbound by design);
- anything else → fail loud (converge hard-fails earlier in the same
  stage, so this is defensive).

`GIT_TERMINAL_PROMPT=0` guarantees a credential requirement fails the
build immediately instead of hanging provisioning on a hidden prompt.
`http.lowSpeedLimit/Time` bound a stalled transfer so a half-dead
tunnel fails loud + retries instead of hanging the boot. The fixture's
CONNECT handler (`dev-proxy-fixture.py` line 56) and verify §3's
HTTPS-200 through the same chain prove `github.com:443` is reachable
via `127.0.0.1:9999` → ssh -R → relay 7891 → fixture.

## Decision: `safe.directory` for the root-owned clone

Proof run #1 surfaced this: the clone and `/usr/local/bin/ngh`
installed correctly, yet `verify-vm.sh`'s `git -C /opt/nine-gh …`
check failed as the guest user with git's ownership guard —
`fatal: detected dubious ownership in repository at '/opt/nine-gh'`
(rc=128, stderr only). The provision therefore adds **one system-level
exception**: `git config --system --add safe.directory /opt/nine-gh`,
guarded so a re-run adds it only when absent (idempotent).

Why this is the safe way to satisfy "usable": the guard exists to stop
git from trusting **user-writable** repositories (a repo another user
controls could inject config/hooks into your git run). `/opt/nine-gh`
is root-owned `0755` — the guest user cannot modify a single byte of
it — so that threat cannot materialise on this path, while every
account (and `verify-vm.sh`, which runs unprivileged) gains a working
`git -C /opt/nine-gh …`. Alternatives rejected: chown the clone to the
guest user (user-writable source that root re-installs globally every
boot = a privilege-escalation-shaped hole), a hand-rolled `.git/config`
grep in verify (hides the usability problem instead of fixing it),
`safe.directory '*'` (far too broad).

## Integrity note (NIN-279) for the mandated clone

The clone URL is mutable HEAD and is **mandated verbatim by the issue**
("git clone https://github.com/nine-ai-2046-1/nine-gh"). Its integrity
model is git-over-HTTPS: TLS server authentication (system CA store)
plus git's own content-addressed object hashing — every fetched object
is verified against the refs, so tampering in transit fails the fetch.
What is deliberately NOT done: pinning a commit SHA (a force-pushed or
GC'd upstream commit would permanently break every fresh build — the
exact "pin breaks the day upstream moves" failure NIN-274 rejected for
the same policy) or re-fetching each boot (a broken upstream commit
cannot break an existing VM). Recorded here as the design decision the
policy asks for.

## Alternatives rejected

- **GitHub's `packages.github.com` apt source**: rejected — new
  outbound host + keyring download for a package the signed Ubuntu
  repos already carry.
- **`~/.local/bin/ngh` symlink**: rejected — per-user, root-invisible,
  profile-dependent ("global" in the issue means every account).
- **User-stage clone + `sudo install`**: rejected — needs sudo inside
  provisioning (system stage is root already) and mixes a system-wide
  artifact into the npm/pip stage.
- **`git pull` on every boot**: rejected — new per-boot network failure
  mode; upstream change would silently alter running VMs.
- **Pinning a commit SHA after clone**: rejected — see integrity note
  (upstream force-push/GC would permanently break fresh builds).
- **Hand-rolling `ngh` instead of cloning nine-gh**: rejected — the
  issue mandates the clone; also keeps a single upstream source of the
  wrapper.
- **Renumbering or restructure of verify-vm sections**: rejected — same
  reasoning as NIN-279/274; only §1 gains lines.

## Proof plan (`principle-prove-it-works`)

1. Static: `bash -n` on `verify-vm.sh` AND on all four embedded
   provision scripts (extracted from the template); `limactl template
   validate` rc=0 on BOTH renders produced with `create-vm.sh`'s exact
   sed commands (present → `9999`, absent → block deleted); grep
   showing no port probing / auto-detect added and only `github.com`
   as a new outbound host.
2. `bash scripts/create-vm.sh nin276-test --proxy 9999` (log
   `/tmp/nin276-create.log`) — marker stays `present`/`9999`.
3. Inside the VM, exact commands for every acceptance criterion:
   `git --version`; `gh --version` (no auth needed); clone evidence
   (`test -d /opt/nine-gh/.git`, `git -C /opt/nine-gh remote -v`,
   `git -C /opt/nine-gh log -1 --oneline`, `ls` the dir); `ngh`
   executable and on PATH **from a non-login shell**
   (`limactl shell … bash -c 'command -v ngh'`), `test -x`, and the
   unauthenticated basic invocation (bare `ngh` → usage, exit 0).
   The wrapper's gh delegation (`ngh --version`, `ngh auth whoami`)
   requires a logged-in `gh` account — honestly stated as deferred to
   the auth issue, not faked.
4. `bash scripts/verify-vm.sh nin276-test` → 0 failed; exact RESULT
   line recorded (expected 32 = old 29 + 3 — honest count, no padding).
5. Proxy path intact: guest outbound HTTPS 200 through the fixture,
   verify §3 (npm registry 200) and isolation canaries pass.
6. Idempotency spot-check: re-run the clone block's logic (origin check
   → "converging no-op", `install -m 0755` again) — no errors.
7. Cleanup: `limactl stop nin276-test && limactl delete nin276-test`;
   final shared state: marker `present` + `port=9999`, fixtures
   7890/9999 alive, `for-verify` Running with `proxy.sh status
   for-verify` rc=0, `nin273-proof` Running.
