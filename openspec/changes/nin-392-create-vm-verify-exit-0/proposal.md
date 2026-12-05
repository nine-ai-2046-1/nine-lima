# Proposal: nin-392-create-vm-verify-exit-0

## Why

`create-vm` still exits 1 at pre-finalize `verify-vm`, so the finalizer never runs and `/var/lib/nine-lima/runtime-finalized` stays absent. After PR #9 landed on `main` (`1e42db7`), a 2026-12-05 13:42–13:51 Asia/Shanghai direct `vm-1` run passed provision, OpenCode, and Tailscale auth, then failed two checks (93 passed, 2 failed). Log: `/Users/magicfuture/Documents/dev-2046/test-2046/repro-20261205-1342-vm-1-pr9-direct.log`.

The failures are:

1. A known host-sensitive path is visible in the guest. The check forbids guest visibility of `$HOME/.ssh`, `$HOME/.config`, or `$PWD`.
2. Proxy path incomplete: the marker is `absent`, but a host listener on `127.0.0.1:7891` is still reported as the SSRF relay.

The goal is a complete direct `create-vm` of `vm-1` that exits 0, including finalizer success. This is not a proposal to retire the §6.1 `NEW_TMPL` skip; that skip did not fire on this rebuilt VM.

## What Changes

- Diagnose each failure against the live artifact before changing code. The idea that failure (1) is only a host `$PWD` colliding with the virtiofs mount parent `/Users/magicfuture` is an unproven hypothesis and MUST be tested first. For failure (2), identify the process that owns `127.0.0.1:7891` (lima-cli relay versus another listener such as a host VPN socks port) before choosing a fix.
- Fix the root cause of each failure so a conforming direct create does not fail those checks, without weakening a real isolation or residual-relay detection.
- Add rerunnable proof for each unit. The delivery gate is: install the branch `create-vm` on the operator Mac, recreate `vm-1` direct (no `--proxy`), and obtain `create-vm` exit 0 with finalizer success and `runtime-finalized` present.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `filesystem/host-lan-isolation`: keep host-sensitive paths from resolving to host data, and stop a conforming direct create from failing the visibility check when the guest cannot actually read those host paths.
- `network/proxy`: when the marker is `absent`, lima-cli MUST tear down its own tunnel and SSRF relay; `verify-vm` MUST NOT treat a foreign `127.0.0.1:7891` listener as an incomplete lima-cli proxy path, and MUST still fail if lima-cli's own relay remains.

## Impact

Likely `scripts/verify-vm.sh` and `scripts/proxy.sh`, possibly `scripts/create-vm.sh`, plus tests. Template `hostLoopback: false` is unchanged. The `NEW_TMPL` skip stays out of this change unless diagnosis shows it is required to reach exit 0, in which case the contract must be reopened with 指揮塔 before it is included.

Out of scope: merging the PR; posting to NIN-387; running `vm-2` or `--proxy` unless required to prove the 7891 residual; putting start-script secrets into Linear, the PR, or reports; deleting old repro logs.
