# Tasks

## 1. Implementation

- [x] 1.1 Extend the existing nftables table with INPUT default deny, narrow host/control/tailnet accepts, and FORWARD default deny.
- [x] 1.2 Add boot and post-auth Tailscale Serve/Funnel reconciliation without clearing authentication.
- [x] 1.3 Extend `verify-vm.sh` for firewall, Tailscale endpoint, Lima network, port-forward, and host-listener audits.
- [x] 1.4 Document the decision and operating constraints in technical docs and the security guide.

## 2. Static verification

- [x] 2.1 Render and validate both marker-present and marker-absent Lima templates.
- [x] 2.2 Run `bash -n` on every changed shell script/provisioning script and validate the OpenSpec change.

## 3. Disposable VM proof

- [x] 3.1 Create `nin272-test --proxy 9999` and run generic verification to zero failures.
- [x] 3.2 Prove a `0.0.0.0` guest canary is blocked from a synthetic non-loopback peer while loopback remains reachable.
- [x] 3.3 Prove host SSH, outbound HTTP 200, loopback proxy, and NIN-270/NIN-271 negative paths still work.
- [x] 3.4 Audit host-side listeners and delete the disposable VM after proof.
- [x] 3.5 Restore/confirm shared marker and proxy fixtures exactly as found.

## 4. Human gate

- [ ] 4.1 On an authenticated VM, prove a same-account peer can reach an explicitly started service while a public non-peer cannot, and confirm `tailscale serve status` and `tailscale funnel status` expose no HTTPS URL.
