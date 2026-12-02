# Proposal: nin-280-template-drift

## Why

The NIN-263 security audit (finding F-02, Medium) proved that template state
had drifted three ways on the host: the repo `templates/hardened.yaml`, the
deployed `~/.lima/_templates/hardened.yaml`, and each instance's
`~/.lima/<name>/lima.yaml` are three different files, so which controls a new
VM actually gets depends on how it was created and audit/verification results
diverge per VM (audit Appendix A.2; disposition D-003 in
`dev/docs/decisions.md`). After the NIN-273 rework the deployed template is
**flag-rendered by design** (it equals the repo rendered with the marker's
port, or with the `portForwards` block removed when the marker is `absent`),
so a naive byte diff of repo vs deployed reports false drift on every healthy
host — and `wallstreet` is a genuine third state (pre-NIN-273 posture).

## What Changes

- **New read-only detector `scripts/check-template-drift.sh [vm-name]`** —
  checks all three layers and exits non-zero when drift exists:
  - **L1 (repo → deployed):** expected deployed file = `render(repo, marker
    port)` produced with the *same two sed commands* `create-vm.sh` uses
    (`__NIN273_PROXY_PORT__` substitution when the marker is `present`, block
    deletion when `absent`), compared with `diff` → reported with a diff
    summary and a re-render hint.
  - **L2 (expected render → each instance):** instances enumerated with
    `limactl list --format '{{.Name}}'`, checked **field level** (not byte
    diff) because `limactl` resolves/normalizes the template into the
    instance file (`base:` expanded, indentation rewritten): `hostLoopback`,
    `propagateProxyEnv`, `vmType`, the mounts set (`location` + `writable`
    pairs) and `portForwards` (`guestPort` must equal the marker's port with
    `ignore: true` when `present`; the block must be gone when `absent` —
    exactly what `create-vm.sh`/`start-vm.sh` patch).
  - Instances **not** built from the hardened template (no
    `HARDENED Lima template` header — `default`,
    `unit-coverage-assessment` on this host) are `SKIP`ped, not drift.
  - Stale pre-NIN-273 instances (`wallstreet`) are reported as
    **stale-template drift with a recreate hint**, per audit F-02.
  - Contract: writes only to a `mktemp` file, no VM boot (`limactl list` +
    file reads), no port probing — the expected port comes **only** from
    the marker's `port=` line (D-005). Exit `0` clean, `1` drift, `2`
    usage/environment error.
- **CLI surface `lima-cli check-drift [name]`** — no name = host-wide
  (L1 + all instances), a name = L1 + that VM only. Chosen over putting it
  in `verify-vm` alone because `verify-vm` is per-VM and requires a *Running*
  instance, while drift must be detectable host-wide, read-only and without
  booting anything (it must also cover Stopped VMs such as `wallstreet`).
- **`verify-vm.sh` section 7** runs the detector scoped to the VM being
  verified and reports failures as `FAIL` → `create-vm`/`verify-vm` fail
  loud instead of proceeding silently (acceptance criterion 2).
- **Behaviour per operation (documented choice):** `check-drift` and
  `verify-vm` **report and fail**; `create-vm`/`start-vm` do **not** fail
  fast pre-flight and do **not** auto-sync anything they do not already own
  — they *are* the writers of the layers they legitimately rewrite
  (`create-vm` re-renders the deployed template and patches the instance
  `portForwards`; `start-vm` re-patches `portForwards`), while posture
  fields and mounts are **never** silently overwritten: only reported, and
  the operator decides (recreate). This satisfies "do not silently overwrite
  a running VM's configuration".
- **Docs:** `dev/docs/tech.md` (component row + F-02 status),
  `guides/toc.md`, `agents/lima-cli/SKILL.md`, audit F-02 rework status,
  `dev/docs/decisions.md` D-003, `lima-cli help`.

## No Sibling Fixes

- Does not modify `templates/hardened.yaml`, `create-vm.sh`, `start-vm.sh`
  or `proxy.sh` (they are the writers the detector mirrors).
- Does not recreate or reconfigure any VM, does not touch the proxy marker,
  and never edits an instance `lima.yaml` — detection only.
- Does not add guest-side checks (NIN-264), monitoring (F-18), or any
  port probing / proxy-port auto-detection (D-005).

## Impact

- Affected specs: ADDED delta under `specs/config/template-drift/spec.md`.
- Affected code: new `scripts/check-template-drift.sh`; `bin/lima-cli`
  (`check-drift` subcommand + usage); `scripts/verify-vm.sh` (section 7).
- Behaviour change worth flagging: `verify-vm` now fails on template/instance
  drift it previously ignored — on a host with a stale instance (e.g.
  `wallstreet`) a host-wide `check-drift` exits 1 until the owner decides
  to recreate it.
