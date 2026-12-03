# Proposal: nin-267-assumed-compromise

## Why

NIN-268 removes the runtime root/sudo baseline, but configuration review alone does not prove what an attacker with an ordinary guest shell can actually reach or modify. NIN-267 composes the filesystem, network, proxy, Tailscale, service, and privilege controls into one bounded behavioral proof.

## What changes

- Add `lima-cli verify-vm <vm> --compromise-test` as a first-class reviewer command.
- Stream an adversarial guest script to the finalized runtime user without sudo, covering identity, privilege, files, network, SSRF, secrets, persistence, and required workloads.
- Add host-side sentinel and listener checks and deterministic cleanup.
- Keep a small mandatory NIN-267 gate in normal verification and document automated and optional real-tailnet review steps.

## Impact

The verifier becomes a required source of operational evidence, not just a configuration inventory. The package-owned Ubuntu setuid/setgid baseline is reported explicitly; the change does not claim perpetual vulnerability freedom from base-distribution packages.
