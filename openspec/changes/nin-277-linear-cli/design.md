# Design: nin-277-linear-cli

## Context

The hardened template ships node/npm (system stage) and
`verify-vm.sh` §1 checks them, but nothing installs the Linear CLI —
`grep linear` over the template and verify script returns zero hits and
`command -v linear` fails on every existing VM. NIN-277 mandates the
clone + install **from source** and explicitly defers auth.

Constraints that shaped the change:

- **Build time only** (issue requirement + house pattern): installs
  happen in the provision stages, runtime never needs sudo/root.
- **NIN-273 proxy path**: the system stage runs converge FIRST, then
  everything else on that path. The clone and `npm ci` are non-apt
  downloads and need proxy env derived from the SAME marker (see
  below).
- **NIN-279 integrity-pin policy**: creation-path downloads must be
  integrity-verified — `npm ci`'s lockfile sha512 enforcement is the
  answer for the dependency tree (see "Integrity note").
- **Shared machine state**: proof must use a disposable VM with
  `--proxy 9999` (marker stays `present`/`9999`); `for-verify` and the
  7890/9999 fixtures are untouchable; no absent-flag tests this cycle.
- The template is flag-rendered: the edit must not disturb the two sed
  renders, and both forms must pass `limactl template validate`.

## Decision: system stage (root), clone to `/opt/linear-cli`

Shape: **system stage clones once to `/opt/linear-cli`, installs
dependencies, builds, then `ln -sfn` the built entry point into
`/usr/local/bin/linear`** — placed immediately after the NIN-276 ngh
block so it inherits that block's marker-validated proxy env and its
`GIT_TERMINAL_PROMPT=0`.

- **Why the system stage**: root can write `/opt` and
  `/usr/local/bin` directly — no `sudo` inside the script, no
  dependence on the passwordless-sudo quirk; the user stage stays
  npm/pip-global-only (it uses `sudo npm -g`, which strips env — the
  system stage avoids that entirely).
- **Why `/usr/local/bin`**: on the default PATH for **every** account
  (guest user and root — `/etc/environment` PATH + login shells), so
  "global inside the VM" holds with zero profile edits; verified in a
  NON-login `bash -c 'command -v linear'` in the proof. The upstream
  installer's default `~/.local/bin` is per-user only (and in the
  system stage `$HOME` is root's — wrong for the guest user).
- **Why `npm ci` and not `npm install`**: `ci` deletes `node_modules`
  and installs EXACTLY what `package-lock.json` pins, verifying every
  package against its recorded sha512 `integrity` hash — deterministic
  and integrity-checked (`npm install` can re-resolve and rewrite the
  lockfile).
- **Why skip `npm ci` when `node_modules` exists**: provision runs on
  EVERY boot; a per-boot `npm ci` would be a per-boot network failure
  mode (the exact thing NIN-276 rejected for the clone). The guard
  makes re-provision a converging no-op with zero network for deps;
  `npm run build` stays unconditional because it is local tsc (no
  network) and re-converges the dist tree + exec bit every boot —
  mirroring NIN-276's re-`install` of `ngh`.

## Decision: symlink, NOT copy — `ln -sfn` into the clone

`dist/bin/linear.js` is an ESM module that imports its siblings
**relatively** (`../cli/app.js`) and its dependencies via
`node_modules` resolution from the clone root. A copied
`/usr/local/bin/linear` would resolve `../cli/app.js` as
`/usr/local/cli/app.js` → instant breakage. A symlink keeps the real
path (`/opt/linear-cli/dist/bin/linear.js`) as the module base — this
is also precisely what upstream's `scripts/install-global.sh` does
(`ln -sfn "$cli_root/dist/bin/linear.js" "$bin_dir/linear"`), verified
on the host: shebang exec through the symlink with relative imports
resolves correctly, rc=0.

Idempotency: `ln -sfn` re-points every boot (converging no-op); the
clone is root-owned `0755` so the guest user cannot rewrite the target
(the threat the ownership guard exists for cannot materialise — hence
the same `safe.directory` exemption reasoning as `/opt/nine-gh`, added
idempotently so `git -C /opt/linear-cli …` works for the unprivileged
verify user).

## Decision: marker-driven proxy env re-used from the NIN-276 block

The NIN-276 block (earlier in the SAME system-stage script) already
reads the marker and exports `http(s)_proxy`/`HTTP(S)_PROXY` +
`no_proxy` for `present`, exports nothing for `absent`, and fails loud
on anything else. The NIN-277 block runs after it and inherits that
env — **the port comes ONLY from the marker written by `--proxy` on
the host (Decision 2026-12-02, no auto-detect, no default)**. No
second marker read, no port probing of any kind. `npm ci` and `git
clone` both honour `http(s)_proxy` natively; `GIT_TERMINAL_PROMPT=0`
guarantees a credential requirement fails the build immediately
instead of hanging provisioning; `http.lowSpeedLimit/Time` bound a
stalled clone. The fixture's CONNECT handler and verify §3's HTTPS-200
through the same chain prove `github.com:443` and
`registry.npmjs.org:443` are reachable via `127.0.0.1:9999` → ssh -R →
relay 7891 → fixture.

## Integrity note (NIN-279)

Two layers, deliberately different:

1. **Dependency tree (the bulk of what gets downloaded)**: pinned by
   `package-lock.json` — all 102 entries carry sha512 `integrity`
   hashes, all resolve to `registry.npmjs.org` (already an allowed
   host). `npm ci` verifies every one; tampering fails the install
   loud. This satisfies the pinning policy outright.
2. **The clone itself**: mutable HEAD, mandated verbatim by the issue
   ("Git clone and install https://github.com/nine-ai-2046-1/
   linear-cli.git"). Integrity model is git-over-HTTPS: TLS server
   authentication + git's content-addressed object hashing. NOT done:
   pinning a commit SHA (force-push/GC upstream would permanently
   break fresh builds — the "pin breaks the day upstream moves"
   failure NIN-274/276 rejected for the same policy) or re-fetching
   each boot (a broken upstream commit cannot break an existing VM).
   Consistent with what NIN-276 did for nine-gh. Recorded here as the
   design decision the policy asks for.

## Auth is out of scope — and provably so

The issue says installing is enough; auth comes later with the user.
The smoke chosen for the build self-verify is `linear --version`
(rc=0, no credentials, no network). The proof additionally runs `linear
me --non-interactive --json` expecting **rc=2 `AUTH_REQUIRED`** with
"No Linear authentication found in folder …" — that failure mode is
the POSITIVE evidence that (a) the binary is installed and invocable
(not "command not found", which would be rc=127) and (b) no auth has
been performed. Nothing in this change creates, stores or requests
credentials.

## Alternatives rejected

- **`npm install -g` from the git URL** (`npm i -g git+https://…`):
  rejected — npm would clone into its own cache (opaque, no visible
  `/opt/linear-cli` origin evidence the acceptance criterion asks for),
  no `npm run build` step (README's from-source build), and the
  fail-loud/idempotent clone contract NIN-276 established would be
  buried inside npm's behaviour.
- **Running upstream `scripts/install-global.sh`**: rejected — it
  targets `$HOME/.local/bin` (in the system stage that's root's home,
  wrong for the guest user) and would need `LINEAR_CLI_BIN_DIR` +
  `sudo` semantics we don't want; its two essential steps (`npm run
  build`, `ln -sfn`) are replicated explicitly instead.
- **Copy the entry point to `/usr/local/bin`** (NIN-276's `install -m
  0755` shape): rejected — relative ESM imports break outside the
  clone (see symlink decision).
- **User-stage install**: rejected — root-owned `/opt` needs sudo from
  the user stage, and `sudo npm` strips the marker-derived proxy env
  (the exact trap the user stage works around with `NPM_PROXY_ARGS`).
- **Pinning a commit SHA / re-fetching each boot**: rejected — see
  integrity note.
- **Renumbering or restructure of verify-vm sections**: rejected —
  same reasoning as NIN-274/276/279; only §1 gains lines.

## Proof plan (`principle-prove-it-works`)

1. Static: `bash -n` on `verify-vm.sh` AND on the embedded provision
   scripts extracted from the template; `limactl template validate`
   rc=0 on BOTH renders produced with `create-vm.sh`'s exact sed
   commands (present → `9999`, absent → block deleted); grep showing
   no port probing / auto-detect added and only `github.com` as a new
   outbound host.
2. `bash scripts/create-vm.sh nin277-test --proxy 9999` (log
   `/tmp/nin277-create.log`) — marker stays `present`/`9999`.
3. Inside the VM, exact commands for every acceptance criterion: clone
   evidence in cloud-init output + `test -d /opt/linear-cli/.git`,
   `git -C /opt/linear-cli remote get-url origin`, `npm ls`/build
   evidence; `command -v linear` from a NON-login shell; `linear
   --version` rc=0; auth-NOT-done (`linear me --non-interactive` →
   rc=2 AUTH_REQUIRED, `linear auth status` → `authenticated: false`);
   `test -L /usr/local/bin/linear` pointing into the clone.
4. `bash scripts/verify-vm.sh nin277-test` → 0 failed; exact RESULT
   line recorded (expected 34 = old 32 + 2 — honest count).
5. Proxy path intact: guest outbound HTTPS 200 through the fixture,
   verify §3 and isolation canaries pass.
6. Idempotency spot-check: re-run the block's logic (origin check →
   "converging no-op", `node_modules` present → npm ci skipped,
   `ln -sfn` again) — no errors.
7. Cleanup: `limactl stop nin277-test && limactl delete nin277-test`;
   final shared state: marker `present` + `port=9999`, fixtures
   7890/9999 alive, `for-verify` Running with `proxy.sh status
   for-verify` rc=0, `nin273-proof` Running.
