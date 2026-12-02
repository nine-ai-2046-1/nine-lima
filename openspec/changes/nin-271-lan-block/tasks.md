# Tasks

## 1. Firewall Policy

- [x] 1.1 Extend the existing NIN-270 nftables table with explicit private IPv4/IPv6 sets, narrow Lima DNS and loopback exceptions, NEW/untracked non-loopback rejects, and counters; verify the script is idempotent and unrelated tables survive.
- [x] 1.2 Keep the existing service/unit and NIN-270 Quad100, peer reply, and peer reject semantics intact; verify the unit remains active/enabled before Tailscale authentication.
- [x] 1.3 Update `verify-vm.sh` with read-only assertions for destination sets and rejection rules; verify it reports the policy without requiring Tailscale authentication.

## 2. Documentation

- [x] 2.1 Update `dev/docs/tech.md` and relevant installation/usage guides with blocked ranges, exceptions, scope boundaries, and commands for generic and authenticated checks; verify all documented commands match the implementation.
- [x] 2.2 Update audit F-05/F-24 status and residual-risk language to reflect NIN-271 LAN enforcement without claiming public-port or proxy-only policy; verify the audit remains evidence-honest.

## 3. Validation

- [x] 3.1 Run `bash -n` on changed shell and both rendered template modes; verify `openspec validate nin-271-lan-block` passes.
- [x] 3.2 On a disposable no-key VM, prove service/rules/counters, routed synthetic IPv4 and IPv6 rejection, public outbound success, the `127.0.0.1:9999` proxy path, Tailscale `NeedsLogin`, and SSH/verify functionality.
- [x] 3.3 Run the firewall script twice and compare normalized rule counts/output to prove idempotence, then clean temporary interfaces/namespaces/routes and the disposable VM.
- [x] 3.4 Restore and verify global shared state (`.proxy-state` present/9999, both fixtures live, `for-verify` untouched and status successful) and record exact final evidence.
- [x] 3.5 Commit and push a conventional NIN-271 commit, post the `[SUCCESS]` evidence, and set the issue to ReadyForReview; verify the pushed branch contains the commit.

## 4. Human Verification

- [ ] 4.1 **Human real-key Tailscale subnet-route proof (deferred):** in an authenticated tailnet, prove VM-originated connections to peer-advertised RFC1918/ULA LAN routes fail while the same peer can initiate an allowed inbound connection to the VM; do not mark without real authenticated evidence.

## Workflow follow-up

- Do not archive the OpenSpec change until reviewer acceptance.
