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
- [x] 3.1 Commit and push `dev/enhancement`, post Linear evidence, and move NIN-268 to ReadyForReview.
- [x] 3.2 Address reviewer re-review findings on `dev/enhancement`: replace hardcoded `lima` user assumptions with dynamic runtime-user resolution (`LIMA_CIDATA_USER` + `getent passwd` fallback), strip all non-root `NOPASSWD` and runtime-user sudoers grants, enforce behavioral `runuser -u "$RUNTIME_USER" -- sudo -n` negative self-checks before writing `runtime-finalized`, assert `runtime_user == id -un` in `verify-vm.sh` and `compromise-guest.sh`, purge Lima `07-etc-environment.sh` proxy leakage from `/etc/environment`, disable host auto-port-forwarding (`guestIP: "0.0.0.0"`, `guestIPMustBeZero: false`, `guestPortRange: [1, 65535]`, `proto: any`, `ignore: true`), and prove end-to-end on a disposable `magicfuture` VM across create, compromise-test, and reboot.
- [x] 3.3 Support host-controlled Tailscale authentication on existing finalized VMs (`lima-cli tailscale <login|auth-key|status>`, `start-vm`, `create-vm`) via transient non-secret cidata params and 256-bit token-gated boot handoff without granting guest `--operator` or runtime `sudo`.
