# Tasks: nin-266-tailscale-install

- [x] 1.1 Install Tailscale from the signed official apt repository and enable `tailscaled` idempotently.
- [x] 1.2 Converge marker-selected proxy environment for the `tailscaled` system service.
- [x] 1.3 Add a root-only stdin/file auth helper with `file:` argument and guaranteed cleanup.
- [x] 2.1 Add create-vm auth-key flags and pre-side-effect validation/redaction.
- [x] 2.2 Make existing authenticated re-runs discard the key without double-authentication; failures return non-zero.
- [x] 3.1 Add read-only Tailscale command/service/auth-state verification.
- [x] 4.1 Update CLI help, installation/verification guides, and `dev/docs/tech.md`.
- [x] 4.2 Add and validate the OpenSpec artifacts; do not archive.
- [x] 5.1 Prove shell syntax and both present/absent template renders.
- [x] 5.2 Prove malformed/fake pre-side-effect behavior without key leakage.
- [x] 6.1 Build a disposable VM without a key; prove install/service/autostart and generic verify (`39 passed, 0 failed`).
- [x] 6.2 Prove a fake key reaches auth, fails loudly, leaves the guest unauthenticated (`NeedsLogin`), and leaks nowhere.
- [x] 6.3 Prove no-key rerun and repeated fake-key failure behavior, then clean up the VM.
- [x] 7.1 Restore/confirm marker `present`, port `9999`, fixtures, and `for-verify` health; commit/push and post review evidence.
- [x] 7.2 Add host-controlled `lima-cli tailscale <login|auth-key|status>` workflow for existing finalized VMs (one-shot interactive `AuthURL` boot session + 256-bit token-gated key handoff without guest `--operator` or runtime `sudo`) and prove live on a disposable finalized VM.
- [ ] **Human real-key authenticated success proof (deferred human-invoked verification):** use `lima-cli tailscale login <name>` or a fresh one-time key over stdin (`lima-cli tailscale auth-key <name> --stdin` / `create-vm --tailscale-auth-key-stdin`), then confirm `tailscaled` active/enabled, `tailscale status`, and `tailscale ip -4`. Do not mark this until a human runs it.
