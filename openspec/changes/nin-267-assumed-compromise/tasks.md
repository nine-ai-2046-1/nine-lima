# Tasks: nin-267-assumed-compromise

- [x] Read NIN-268 finalizer/evidence and sibling security controls.
- [x] Add an unprivileged, bounded guest assumed-compromise script.
- [x] Add host sentinel/listener coordination and aggregate PASS/FAIL output.
- [x] Expose `verify-vm --compromise-test` through `lima-cli`.
- [x] Add mandatory normal-verifier quick-gate coverage.
- [x] Add reviewer guide with exact commands and optional authenticated-tailnet checks.
- [x] Validate scripts and OpenSpec artifacts.
- [x] Prove normal verification and the exact zero-failure attack matrix on a fresh VM.
- [x] Prove enforcement survives reboot, clean the disposable VM, and restore shared state.
- [x] Add unprivileged Tailscale daemon mutation denial checks (`OperatorUser` unset, `tailscale up/down/set/funnel/serve/logout` denied, no runtime handoff socket) to `scripts/compromise-guest.sh`.
- [x] Post [SUCCESS], move NIN-267 to ReadyForReview, commit and push; do not archive.
