# Proposal: nin-274-install-runtimes

## Why

NIN-274: "Install Python, Node.js (JavaScript and TypeScript, npm, npx),
and Rust (cargo)" inside the VM, **at build time** so using the tools at
runtime never needs sudo or root, with every acceptance criterion proven
on a real VM (`principle-prove-it-works`).

Gap analysis against the CURRENT code (HEAD `6dd60d1`), verified rather
than assumed:

- **Python — already there**: `templates/hardened.yaml` system provision
  installs `python3 python3-pip python3-venv`; `verify-vm.sh` §1 checks
  `python3` and `pip3`. No install gap; proof only.
- **Node.js + npm + npx — already there**: system provision installs
  `nodejs npm` (npx ships with npm); `verify-vm.sh` §1 checks `node`,
  `npm`, `npx`. No install gap; proof only.
- **TypeScript — missing**: no `typescript` package and no `tsc`
  reference anywhere in the repo. The criteria ("Node.js is installed
  with JavaScript and TypeScript support") require the support to exist
  at install time — not to be fetched on demand by a later `npx` — so
  `typescript` joins the build-time `npm install -g`.
- **Rust — missing entirely**: no `rustc`/`cargo` in the template and no
  check in `verify-vm.sh`.

## What Changes

- **`templates/hardened.yaml`**:
  - system provision `apt_install()` gains
    `rustc cargo rustfmt rust-clippy` (signed Ubuntu 26.10 repos,
    candidate `1.97.1ubuntu1`), plus fail-fast
    `command -v cargo` / `command -v rustc`.
  - user provision's `npm install -g @opencode/cli` becomes
    `npm install -g @opencode/cli typescript`, with a `tsc --version`
    self-verify next to the `opencode --version` one.
  - header claim updated. The `__NIN273_PROXY_PORT__` placeholder and
    `# NIN273-PORTFORWARDS-START/END` markers are untouched — both
    render forms still pass `limactl template validate`.
- **`scripts/verify-vm.sh`**: §1 gains `check_cmd tsc`, `check_cmd
  cargo`, `check_cmd rustc` (7 → 10 toolchain checks). Section numbering
  unchanged.
- **Docs (minimal, truthful to the proof)**: `dev/docs/tech.md`
  provision bullets; `guides/03-usage-and-workflows.md` toolchain table
  (its Rust rows claim "Rustup 1.99.1" — corrected to what the proof VM
  actually shows; TypeScript row added); `guides/toc.md` version line if
  it enumerates Rust.
- **Proof**: disposable VM `nin274-test` built with
  `create-vm.sh --proxy 9999` — every acceptance criterion with exact
  commands/outputs (including a TS compile smoke and a `cargo new` +
  build hello-world, all as the non-root guest user), `verify-vm.sh`
  green with the exact RESULT line, proxy path intact, both template
  renders validate.

## No Sibling Fixes

- Does **not** uninstall or change anything on existing VMs
  (`for-verify`, `nin273-proof` are live; the proof is about NEW VMs).
- Does not touch the proxy marker/relay/fixtures, `create-vm.sh` render
  seds, section numbering, isolation posture, or any other issue's
  artifacts; does not add any outbound host beyond
  `registry.npmjs.org` (already used) and the signed Ubuntu repos
  (already used); no `rustup`/`static.rust-lang.org`.
- Does not archive any OpenSpec change.

## Impact

- Affected specs: ADDED delta under
  `specs/config/vm-toolchain/spec.md`.
- Affected code: `templates/hardened.yaml`, `scripts/verify-vm.sh`.
- Behaviour changes worth flagging: new VMs gain `rustc`, `cargo`,
  `rustfmt`, `cargo-clippy` (apt, ~317 MB unpacked) and global `tsc`;
  `verify-vm.sh` runs 3 more checks (26 → 29 with marker present —
  recorded honestly in the proof); re-provisioning an existing VM is a
  converging no-op (apt + `npm -g` are idempotent).
