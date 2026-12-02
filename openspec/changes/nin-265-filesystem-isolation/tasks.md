# Tasks

## 1. Template Filesystem Controls

- [x] 1.1 Add a root-owned guest filesystem posture guard that validates the exact read-only virtiofs allowlist and rejected sharing mount types; verify it exits zero on the intended mount table and non-zero on synthetic drift.
- [x] 1.2 Add and enable a boot-time oneshot for the guard plus narrow masks for unused SMB/NFS/Docker/Podman/containerd services; verify repeated provisioning is idempotent and the guard passes on a fresh VM.
- [x] 1.3 Add template comments documenting the host/LAN filesystem trust boundary and NIN-268 residual; verify the rendered YAML retains the single mount and all SSH forwarding fields are false.

## 2. Read-only Verification

- [x] 2.1 Extend `verify-vm.sh` with exact Lima mount allowlist, fstab, runtime `findmnt`, no-writable-host-mount, and host-path-invisibility checks; verify a conforming VM reports each control and no host file is created.
- [x] 2.2 Add verifier checks for SSH agent/X11/public-key forwarding, SSHFS/SMB/NFS client/server absence, sharing-service posture, and Docker/containerd command absence; verify the aggregate exceeds 50 checks on a fresh VM.
- [x] 2.3 Update operator/security documentation with the baseline, verification commands, supported boundaries, and honest guest-root residual; verify commands match implemented paths.

## 3. Integration Proof

- [x] 3.1 Validate both proxy and no-proxy template renders, `bash -n` every changed shell script, and `openspec validate nin-265-filesystem-isolation`; verify exact zero-failure validation output.
- [x] 3.2 Prove on disposable `nin265-test --proxy 9999` that mount/fstab are exact, shared writes fail, host sensitive paths and a temporary host sentinel are unavailable, sharing tools/services are absent, and `verify-vm.sh` reports 0 failed with 50+ passed.
- [x] 3.3 Prove host-side state is unchanged, marker remains present/9999, fixtures 7890/9999 remain alive, `for-verify` and `nin273-proof` remain healthy, then delete the disposable VM; verify each check explicitly.
- [x] 3.4 Commit and push the conventional NIN-265 commit, post `[SUCCESS]` with exact proof, and set the issue ReadyForReview; verify remote contains the commit.

## Workflow follow-up

- Do not archive this OpenSpec change before reviewer acceptance.
