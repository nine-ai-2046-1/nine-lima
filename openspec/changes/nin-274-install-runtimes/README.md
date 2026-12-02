# nin-274-install-runtimes

Install the remaining runtimes at build time in the hardened template — Rust (`rustc`/`cargo`/`rustfmt`/`cargo-clippy` from the signed Ubuntu repos, system stage) and TypeScript (global `tsc`, user stage alongside opencode) — while Python and Node.js/npm/npx are already present; `verify-vm.sh` §1 gains `tsc`/`cargo`/`rustc` checks, and every acceptance criterion is proven on a disposable VM with `--proxy 9999`.
