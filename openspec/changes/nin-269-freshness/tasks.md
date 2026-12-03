# Tasks: nin-269-freshness

## 1. Provisioning policy

- [x] 1.1 Install `unattended-upgrades` explicitly from signed Ubuntu repositories.
- [x] 1.2 Run post-proxy `apt-get dist-upgrade`; reject failure, holds, and residual candidates.
- [x] 1.3 Configure security-only origins and daily APT timers with no package pin/downgrade/removal or automatic reboot.
- [x] 1.4 Preserve build-time latest OpenCode/TypeScript resolution and define explicit rebuild for non-APT freshness.

## 2. Verification

- [x] 2.1 Add read-only freshness checks to full `verify-vm.sh` and `--freshness-only` mode.
- [x] 2.2 Check APT age, holds, pending all/security candidates, unattended policy/timers/dry-run, reboot state, OpenCode npm latest, and tool versions/commits.
- [x] 2.3 Expose the user command through `lima-cli verify-vm` help.

## 3. Documentation and OpenSpec

- [x] 3.1 Record point-in-time limitations, rebuild/restart policy, and non-CVE permanence in the policy and technical docs.
- [x] 3.2 Add config freshness delta spec and D-010.
- [x] 3.3 Validate `openspec validate nin-269-freshness` and do not archive it.

## 4. Proof

- [x] 4.1 Both proxy/direct renders validate; all changed shell/YAML entrypoints pass syntax checks.
- [x] 4.2 Disposable `nin269-test --proxy 9999` completed build convergence and reported unattended timers active, 0 holds/pending APT candidates, OpenCode equal to npm latest, functional tools, and `RESULT: 81 passed, 0 failed`. The fixture exposed transient tunnel resets/hash-mismatch downloads, so signed packages were retried/converged from APT before the final proof; no verification used a bypassed hash check.
- [x] 4.3 Proxy marker/fixtures are restored to their original state and the disposable VM is deleted.
- [x] 4.4 Conventional commit is pushed and Linear receives `[SUCCESS]` + ReadyForReview.
