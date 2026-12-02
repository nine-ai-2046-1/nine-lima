# Tasks

## 1. Credential and CLI Contract

- [x] 1.1 Add complete OpenCode username/password-stdin/port option validation before create-vm side effects; verify invalid cases leave marker/template/VM state unchanged.
- [x] 1.2 Add secure guest credential configuration and redaction behavior; verify the password is absent from command output, template, marker, process arguments, and persistent logs.
- [x] 1.3 Update lima-cli/help/docs with flag syntax, fixed OpenCode upstream username rationale, and the authenticated tailnet command; verify examples match executable behavior.

## 2. Managed Service and Access Gateway

- [x] 2.1 Add systemd user units for managed OpenCode service mode and the authenticated access gateway; verify active/enabled state and restart recovery on a disposable VM.
- [x] 2.2 Configure a loopback OpenCode backend plus supplied-credential external gateway on the chosen port; verify no/wrong auth is rejected and correct auth reaches `/api/info`.
- [x] 2.3 Rely on NIN-272 firewall policy for Tailscale-only ingress; verify wildcard binding and synthetic non-tailnet denial without adding Lima or Tailscale public forwarding.
- [x] 2.4 Integrate proxy environment refresh and idempotent service restart with `proxy.sh sync-env`; verify HTTPS outbound causes a fixture request-log delta after restart.

## 3. Installation and Generic Verification

- [x] 3.1 Keep `@opencode/cli` unpinned and add a fail-loud installed-versus-latest version assertion; verify static grep and provisioning implementation.
- [x] 3.2 Extend `verify-vm.sh` with service state, credential posture, bind, firewall, auth, and proxy inheritance checks; verify `RESULT: 57 passed, 0 failed` on `nin275-test`.

## 4. Proof and Integrity

- [x] 4.1 Render and validate marker-present and marker-absent templates; run `bash -n` on changed shell scripts and `openspec validate nin-275-opencode-service`.
- [x] 4.2 Run no-auto-detect, no-public-forward, no-tunnel, secret persistence, and invalid-input pre-side-effect static checks.
- [x] 4.3 Create `nin275-test --proxy 9999`, run live auth/restart/outbound/synthetic-ingress proofs, then stop and delete the VM; verify fixtures remain live and marker ends exactly `present` + `port=9999`.
- [x] 4.4 Record the exact human-only real-tailnet positive and public-negative commands without claiming completion.

## Workflow follow-up

- Do not archive this change until reviewer acceptance.
