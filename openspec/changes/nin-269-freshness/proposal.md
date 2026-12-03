# Proposal: nin-269-freshness

## Why

The hardened VM already moved APT updates after proxy convergence, but did not fail on residual candidates, did not explicitly converge unattended security maintenance, and could not distinguish a successful update command from an actually current, reboot-aware point-in-time image. The issue requires an honest policy and executable evidence rather than a perpetual “zero CVEs” assertion.

## What Changes

- At each VM provision, update signed APT metadata, install the requested toolchain, perform a full candidate upgrade, reject package holds, and fail while any APT candidate remains pending.
- Install and configure `unattended-upgrades` for Ubuntu security pockets only. Keep automatic reboot disabled; expose reboot-required state for operator action.
- Preserve latest-at-build semantics for unpinned global OpenCode and other existing build-time sources. Do not add version pins, holds, or downgrade behavior.
- Add `lima-cli verify-vm <name> --freshness-only`, also included in full verification. It checks timers/policy, package-index age, APT simulations, pending security packages, holds, unattended dry-run, reboot state, OpenCode versus npm `latest`, and tool versions.
- Document the lifecycle: unattended APT security after build; explicit VM recreation (and the disposable proof path) for non-APT software and template changes; point-in-time evidence is not a claim that zero CVEs remain forever.

## Impact

- Affected code: `templates/hardened.yaml`, `scripts/verify-vm.sh`, `bin/lima-cli`.
- Affected docs/specs: a new `config/vm-freshness` delta, technical overview, user lifecycle guidance, and decision D-010.
- No live VM is automatically upgraded or rebooted by verification. Existing VMs require an explicit `create-vm` re-provision/recreate decision by the operator.
