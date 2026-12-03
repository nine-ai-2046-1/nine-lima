# Tasks: nin-268-no-runtime-root

- [x] 1.1 Audit and migrate runtime sudo dependencies in create-vm, start-vm, proxy, verify, and guest helpers.
- [x] 1.2 Move global npm/OpenCode/TypeScript installation into Lima's root system provision stage.
- [x] 1.3 Generate safe root-owned hashed build evidence, including privileged synthetic ingress proof.
- [x] 1.4 Implement an idempotent last-stage runtime finalizer for groups, sudoers, root password, and SSH root login.
- [x] 1.5 Convert policy changes to stop/start root provisioning and reject Tailscale keys for existing VMs.
- [x] 1.6 Convert post-finalization verification to evidence plus unprivileged canaries.
- [x] 2.1 Validate shell syntax, both template renders, OpenSpec, static privilege paths, and secret scanning.
- [x] 2.2 Prove a fresh `nin268-proof` VM reaches ready after provision, evidence, and finalizer ordering; continue past Lima's fixed cloud-init monitor timeout by waiting on `/run/lima-boot-done`.
- [x] 2.3 Prove sudo true/id/list, su, groups, root password, and SSH root privilege negatives after Ready.
- [x] 2.4 Prove unprivileged verify, outbound/proxy, OpenCode 401/401/200, cron, Tailscale, and firewall behavior.
- [x] 2.5 Prove same-policy restart, proxy/direct round-trip, and reboot persistence remain finalized.
- [x] 2.6 Delete only the disposable VM, restore the initially absent global marker/fixtures, and retain proof logs under `/tmp`.
- [ ] 3.1 Commit and push `dev/enhancement`, fast-forward and push `main`, post Linear evidence, and move only NIN-268 to ReadyForReview.
