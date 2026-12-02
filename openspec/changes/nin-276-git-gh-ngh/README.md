# nin-276-git-gh-ngh

Install `gh` from the signed Ubuntu repos and clone `nine-gh` at build time (system stage, marker-driven proxy env, no auto-detect) with `ngh` installed globally to `/usr/local/bin/ngh` — `git` was already present; `verify-vm.sh` §1 gains `gh`/`ngh`/`nine-gh` checks (29 → 32), and every acceptance criterion is proven on a disposable VM with `--proxy 9999`.
