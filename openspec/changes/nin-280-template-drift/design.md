# Design: nin-280-template-drift

## Context

- Three artifacts must agree, but they are **not** the same bytes:
  1. repo `templates/hardened.yaml` (contains the `__NIN273_PROXY_PORT__`
     placeholder and the `# NIN273-PORTFORWARDS-START/END` markers);
  2. deployed `~/.lima/_templates/hardened.yaml` — **flag-rendered by
     design** since NIN-273: `create-vm.sh:117-124` renders it from
     `--proxy` on every run (`present` → substitute the port, `absent` →
     delete the block), `build-and-deploy.sh:116-128` installs the
     `absent` form as a placeholder;
  3. instance `~/.lima/<name>/lima.yaml` — created by `limactl start
     template:hardened`, then patched in place by `create-vm.sh:150-183` /
     `start-vm.sh:128-154` (present → `guestPort: <port>` substituted or
     the block appended; absent → the block removed).
- `limactl` **resolves** the template into the instance file: `base:
  template:_images/ubuntu` is expanded away, top-level lists are
  re-indented, comments are reflowed. Measured on this host: a byte diff of
  `render(repo, 9999)` vs `nin273-proof/lima.yaml` differs on `base:`,
  `mounts:` indentation, `ssh:` comment spacing and the `provision:` block
  even though the VM is perfectly consistent — so **byte comparison is only
  meaningful for L1 (repo → deployed)**, which `create-vm.sh` itself treats
  as a byte comparison (`cmp -s` before backing up).
- The expected port may only come from the marker
  `~/lima-shared/.proxy-state` (`present` + `port=<N>` / `absent`),
  written solely from `--proxy` — D-005 forbids probing any port.

## Decision: one read-only detector, two comparison strategies

```
repo templates/hardened.yaml
        │  render(marker port)   ← identical seds to create-vm.sh:117-124
        ▼
   ┌───────────── L1: byte diff (cmp + diff -u) ─────────────┐
   ▼                                                          │
deployed ~/.lima/_templates/hardened.yaml                      │ expected
        │                                                      │ state
        │  limactl resolves at create; create-vm/start-vm      │
        │  patch portForwards afterwards                       │
        ▼                                                      ▼
instance ~/.lima/<name>/lima.yaml  ── L2: field comparison ────┘
   hostLoopback · propagateProxyEnv · vmType · mounts set · portForwards
   (enumerated with `limactl list`, incl. Stopped VMs)
```

- **L1 = byte diff** against `mktemp` render. Any difference is drift, with
  `diff -u` (trimmed) and a re-render hint. This is the layer that catches
  "deployed was rendered by `build-and-deploy` (absent form) while the
  marker says `present port=9999`".
- **L2 = field-level expectation derived from the same render** (never a
  second hand-maintained list of values, so the detector cannot itself
  drift from the template): `hostLoopback`, `propagateProxyEnv`, `vmType`
  are read from the rendered template with an anchored
  `^[[:space:]]*<key>:` awk match (comment lines such as
  `# 之前 hostLoopback: true …` cannot match); mounts are normalized to
  `location writable=<bool>` pairs and compared as a set; `portForwards`
  is checked against the marker using the exact patch semantics of
  `create-vm.sh`/`start-vm.sh` (`guestPort` == marker port + `ignore: true`
  when present, block absent when absent).
- **Classification:** an instance without the `HARDENED Lima template`
  header is out of scope → `SKIP` (e.g. `default`, which has
  `vmType: null`, and `unit-coverage-assessment`). A hardened-template
  instance whose posture fields disagree (e.g. `wallstreet`,
  `hostLoopback: true`, `propagateProxyEnv` unset) is **stale-template
  drift → recreate hint** — never a suggestion to hand-edit the file.
- **Marker is the only port source** (D-005): `port=` line parsed with
  `sed -n 's/^port=//p'`, validated 1–65535; missing marker or invalid
  port is itself reported as drift (state undefined) with a hint to run
  `create-vm --proxy <port>` — never a guess, never a probe.

## Decision: exit codes and read-only guarantee

| Exit | Meaning |
|---|---|
| 0 | no drift (all checked layers consistent) |
| 1 | drift detected (or marker unusable) — usable as a CI/script gate |
| 2 | usage / environment error (unknown option, missing VM, no repo template, no limactl) |

Read-only is enforced structurally: the script's only write target is a
`mktemp` file removed by an `EXIT` trap; it never opens `TEMPLATE_DST`,
any `lima.yaml` or the marker for writing, never calls `limactl start|
shell|stop`, and contains no socket code (`nc`/`curl`/`/dev/tcp`/`lsof`
grep proof in the issue evidence).

## Decision: where the command lives (and why not only in `verify-vm`)

- `scripts/check-template-drift.sh` is the single implementation;
  `lima-cli check-drift [name]` is a thin `exec` wrapper (same dispatch
  pattern as `verify-vm`/`proxy`); `verify-vm.sh` section 7 calls the same
  script scoped to `$VM` so `create-vm`'s final verification fails loud.
- Rejected: folding it into `verify-vm` only — `verify-vm` requires a
  *Running* instance and is per-VM, but drift must be checked host-wide,
  cheaply, including Stopped VMs (`wallstreet`), with no boot.
- Rejected: auto-sync in `create-vm`/`start-vm` beyond what they already
  write — silently rewriting posture fields/mounts of an existing instance
  is explicitly forbidden by the issue ("report the diff and let the
  operator decide"); `create-vm`/`start-vm` keep their current writes
  (deployed render, `portForwards` patch), which are the layers they own.

## Proof plan (run on the real host)

1. **Clean:** `check-template-drift.sh for-verify` and `… nin273-proof` →
   exit 0; a fully synthetic clean host (fake `HOME`, marker `present
   port=9999`, rendered deployed, real instance copy) → exit 0 with no
   extra noise.
2. **Deployed-layer drift:** append one comment line to the deployed
   template → exit 1 naming the file with a diff summary; restore from a
   `cp` backup and verify md5 before/after → re-run → exit 0.
3. **Instance layer:** `check-template-drift.sh wallstreet` (Stopped, read
   only) → exit 1 with four findings + recreate hints; plus an isolated
   fake-`HOME` instance perturbation (hostLoopback flip + extra writable
   mount) proving each finding independently without touching a real VM.
4. **`verify-vm` integration:** perturbed deployed template →
   `verify-vm nin273-proof` section 7 `FAIL`, overall exit 1 (27 passed /
   1 failed); restore → `PASS`, exit 0 (28/0).
5. Static: `bash -n` on every changed script; grep proof of no probe code.
