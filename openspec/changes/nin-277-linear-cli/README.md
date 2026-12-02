# nin-277-linear-cli

Clone `https://github.com/nine-ai-2046-1/linear-cli` at build time (system stage, marker-driven proxy env, no auto-detect) and install it FROM SOURCE — `npm ci` (lockfile sha512 integrity), `npm run build` (tsc), symlink `dist/bin/linear.js` → `/usr/local/bin/linear` (global, every account, non-login PATH) — with `verify-vm.sh` §1 gaining `linear`/`linear-cli` checks (32 → 34) and every acceptance criterion proven on a disposable VM with `--proxy 9999`, including the auth-NOT-done state (`linear me` → rc=2 AUTH_REQUIRED).
