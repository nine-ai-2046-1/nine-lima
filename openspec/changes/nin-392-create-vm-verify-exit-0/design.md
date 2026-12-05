# Design

## Context

NIN-265 already requires that host paths outside the `~/lima-shared` allowlist do not resolve to host data. NIN-273 already requires that a marker of `absent` means direct outbound, and that any held lima-cli tunnel and relay are torn down. The 13:42 direct run still failed those two `verify-vm` checks. This change diagnoses why, then makes the smallest fix that restores a green direct `create-vm` without weakening the existing contracts.

## Goals / Non-Goals

**Goals:**

- Prove or disprove each failure premise with recorded evidence before writing a fix.
- Restore `create-vm` exit 0 on a real direct `vm-1` run, including finalizer / `runtime-finalized`.
- Keep genuine host-path leaks and leftover lima-cli relays as hard failures.

**Non-Goals:**

- Retiring the `NEW_TMPL` skip, unless it is shown to block exit 0.
- Changing `hostLoopback`, MuCloud settings, or the Clash narrow-path design.
- Claiming a self-report or a unit-test-only run as the delivery gate.

## Decisions

### Diagnose before choosing a code change

Failure (1) hypothesis (unproven): `verify-vm` treats host `$PWD` as visible because it matches a path that exists in the guest as the virtiofs mount parent (`/Users/magicfuture` for `~/lima-shared`), while `../.ssh`, `../.config`, and `Documents` traversal already passed. This MUST be tested by recording the host CWD of the failing run, then repeating the same probe from a CWD under the start-script directory and from the home / mount-parent path. A fix may proceed only after that evidence.

Failure (2) hypothesis (unproven): either lima-cli left its SSRF relay on `127.0.0.1:7891` after `ensure` reported no tunnel/relay for `marker=absent`, or `verify-vm` / `proxy.sh status` attributed a foreign listener on 7891 to the lima-cli relay. The owner process MUST be identified from a live or reconstructed artifact before the fix is chosen. A leftover lima-cli relay is cleaned up (NIN-273 already requires teardown on `absent`). A foreign listener MUST NOT fail a direct path check, and MUST NOT be torn down by lima-cli.

### Do not weaken the checks to get a green run

Rejected: skipping `$PWD` unconditionally, skipping §6 on direct VMs, or ignoring every 7891 listener. The intended isolation and residual-relay detection stay in force.

### Live gate uses a clean vm-1 recreate

Old logs are kept. Evidence is captured before any delete on a failed run. `vm-1` may be stopped and deleted only for this clean proof. `vm-2` / `--proxy` are used only if diagnosis of the 7891 residual requires them.

## Risks / Trade-offs

- [A CWD collision fix could hide a real mount leak] → Only treat a path as a false fail when probes show the guest cannot read host `.ssh` / `.config` / other host data; keep those probes in verification.
- [Tearing down 7891 could kill a host VPN socks port] → Tear down only lima-cli's own relay process; identify the owner first.
- [A later residual from a previous proxy VM] → `ensure` / create-vm without `--proxy` MUST be idempotent: marker `absent` converges to no lima-cli tunnel or relay.

## Migration Plan

Install the branch scripts on the operator host, recreate `vm-1` direct, and keep the previous `create-vm.sh` backup pattern already used for PR #9. Rollback is reinstalling `main` / the existing backup. No host VPN config is migrated.
