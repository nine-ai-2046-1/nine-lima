# Design: nin-274-install-runtimes

## Context

The hardened template already ships Python (`python3 python3-pip
python3-venv`) and Node.js (`nodejs npm`, npx included) from the signed
Ubuntu repos in the `mode: system` provision, and `verify-vm.sh` §1
already checks `node/npm/npx/python3/pip3`. The real gaps are **Rust**
(completely absent) and **TypeScript** (`tsc` appears nowhere).

Constraints that shaped the change:

- **Build time only** (issue requirement): installs happen in the
  provision stages, so runtime never needs sudo/root. Everything added
  lands on the default PATH (`/usr/bin` for apt, `/usr/local/bin` for
  `npm -g` as root) — no shell profile edits.
- **NIN-273 proxy path**: the system stage runs converge FIRST (writes
  proxy-only apt config, waits for a functional tunnel when
  marker=present), then apt on that path with a 3× retry. Anything
  installed via apt rides the already-proven path; the user stage
  already exports marker-derived proxy env for npm.
- **NIN-279 integrity-pin policy**: any *download* added to the creation
  path must be integrity-pinned; a pinned-by-SHA256 mutable "latest"
  URL breaks the day upstream releases (fail-loud but permanently red).
  Signature-verified signed repos are the stronger, zero-maintenance
  answer — and are what the rest of the toolchain already uses.
- **Shared machine state**: proof must use a disposable VM with
  `--proxy 9999` (marker stays `present`/`9999`); `for-verify` and the
  7890/9999 fixtures are untouchable; no absent-flag tests this cycle.
- The template is flag-rendered (`__NIN273_PROXY_PORT__` /
  `# NIN273-PORTFORWARDS-START…END`): the edit must not disturb the two
  sed renders, and both forms must pass `limactl template validate`.

## Decision: Rust from apt, not rustup

Add `rustc cargo rustfmt rust-clippy` to the existing `apt_install()`.
Facts (checked on `nin273-proof` with `apt-cache policy/show` and
`apt-get -s`): base image is **Ubuntu 26.10**, signed repos carry
**1.97.1ubuntu1** (current stable line), 11 packages / **~317 MB**
unpacked (core rustc+cargo ≈ 295 MB, rustfmt 6 MB, clippy 15 MB).

Why apt wins over rustup for THIS repo:

1. **Zero new outbound hosts** — rustup adds `static.rust-lang.org`
   (plus `sh.rustup.rs`); apt reuses the exact repos nodejs/python
   already come from. The issue's isolation posture is "no new outbound
   hosts beyond what is required", and apt requires none.
2. **Integrity** — signed-repo verification satisfies the NIN-279
   pinning policy outright; no mutable `latest` URL to pin or refresh.
3. **Reliability through the proxy** — the converge→apt ordering and
   retry loop are the proven first-boot path; a curl-pipe-sh installer
   would need its own proxy-env plumbing and failure handling.
4. **Runtime no-sudo** — binaries in `/usr/bin`, on PATH for every
   user; no `~/.cargo` PATH shim, no `rustup-init` profile mutation.
5. **Lean** — ~317 MB vs rustup default profile (~600 MB) or minimal
   (~350 MB + a new host); re-run is a converging no-op.

"Usual toolchain commands" is covered by `rustc`, `cargo`, `rustdoc`
(ships with rustc), `rustfmt` and `cargo-clippy` — the same set
rustup's default profile gives, without rustup itself.

## Decision: TypeScript as a global npm package at build time

The criteria say Node.js is *installed with* TypeScript support, and
that installation happens at build time — on-demand `npx tsc` would
mean the VM does not have the support until someone first fetches it
(another runtime network dependency). So `typescript` is appended to
the existing build-time `npm install -g @opencode/cli typescript` in
the `mode: user` stage:

- same host (`registry.npmjs.org`) already used for opencode — no new
  outbound host;
- marker-derived proxy env is already exported there (present case),
  and the absent case is direct by design;
- `npm -g` is idempotent; a `tsc --version` self-verify sits next to
  `opencode --version` so a broken install fails provisioning loud.

## Alternatives rejected

- **rustup (`curl sh.rustup.rs | sh -y --profile minimal`)**: rejected
  — new outbound host, unpinned-download policy problem (or a pin that
  breaks on every rustup release), extra proxy/PATH plumbing, larger
  on-disk cost; apt's 1.97.1 makes the version argument moot.
- **npx-availability-only for TypeScript**: rejected — criteria read as
  support present at install time; also leaves `tsc` unverifiable
  offline.
- **Install Rust in the user stage via rustup**: rejected — same issues,
  plus `~/.rustup`/`~/.cargo` state that re-provisioning must manage.
- **`build-essential` instead of the rustc dependency chain**: rejected
  — out of scope; apt pulls exactly what `rustc` needs (gcc, libc-dev,
  binutils) as dependencies.
- **Renumbering or restructure of verify-vm sections**: rejected — same
  reasoning as NIN-279; only §1 gains lines.

## Proof plan (`principle-prove-it-works`)

1. Static: `bash -n` on `verify-vm.sh`; `limactl template validate`
   rc=0 on BOTH renders produced with `create-vm.sh`'s exact sed
   commands (present → `9999`, absent → block deleted); grep showing no
   port probing / no new host in the diff.
2. `bash scripts/create-vm.sh nin274-test --proxy 9999` (log
   `/tmp/nin274-create.log`) — marker stays `present`/`9999`.
3. Inside the VM, as the non-root guest user (`id -u` = 1000), exact
   commands for every criterion: `python3 --version` (+ `-c` smoke),
   `node -v`, `npm -v`, `npx --version`, `tsc --version` (+ a tiny
   `.ts` → `tsc` → `node` compile smoke), `cargo --version`,
   `rustc --version` (+ `cargo new`/`cargo build` hello-world in `/tmp`,
   removed afterwards), plus `npm ls -g --depth=0` showing `typescript`.
4. `bash scripts/verify-vm.sh nin274-test` → 0 failed; exact RESULT
   line recorded (expected 29 = old 26 + 3 — honest count, no padding).
5. Proxy path intact: guest outbound HTTP 200 via the fixture,
   verify §3 (npm registry 200) and isolation canaries pass.
6. Cleanup: `limactl stop nin274-test && limactl delete nin274-test`;
   final shared state: marker `present` + `port=9999`, fixtures
   7890/9999 alive, `for-verify` Running with `proxy.sh status
   for-verify` rc=0, `nin273-proof` Running.
