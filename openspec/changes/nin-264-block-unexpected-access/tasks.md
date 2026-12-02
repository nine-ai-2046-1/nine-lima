# Tasks

## 1. Composite audit and verifier

- [x] 1.1 Audit NIN-265, NIN-266, NIN-270, NIN-271, NIN-272, and NIN-275 for overlap, missing integration checks, and true residuals.
- [x] 1.2 Make verification fail on non-false or missing `hostLoopback` and explicitly prove the host `limactl` SSH path.
- [x] 1.3 Add a cleaned-up synthetic public-ingress behavior probe for an all-address listener while retaining loopback.
- [x] 1.4 Extend configured OpenCode verification to reject known placeholder credentials and detect service argv leakage.
- [x] 1.5 Repair the managed-service user resolver so a Lima-preserved UID below 1000 can enable systemd lingering.
- [x] 1.6 Document the composite boundary, intended positive controls, and limitations.

## 2. Static verification

- [x] 2.1 Render and validate marker-present and marker-absent Lima templates.
- [x] 2.2 Run `bash -n` on changed shell scripts and `openspec validate nin-264-block-unexpected-access` without archiving.
- [x] 2.3 Confirm no test secret or default credential is committed and no public forwarding/tunnel is added.

## 3. Disposable VM proof

- [x] 3.1 Create `nin264-test --proxy 9999` with caller-supplied OpenCode credentials.
- [x] 3.2 Run the composite verifier and require exact `RESULT 0 failed` (`RESULT: 76 passed, 0 failed`).
- [x] 3.3 Confirm host `limactl` SSH and proxy status work; unauthenticated/wrong OpenCode is rejected; synthetic public ingress is rejected; no secret/default is exposed.
- [x] 3.4 Preserve `present` plus `port=9999`, keep fixtures on 9999 and 7890 live, and delete the disposable VM.

## 4. Human gate

- [ ] 4.1 On an authenticated VM, prove a same-account peer can reach OpenCode with valid credentials while missing/wrong credentials and an independent public non-peer cannot; confirm no Serve/Funnel HTTPS endpoint exists.
