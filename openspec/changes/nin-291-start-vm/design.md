# Design: nin-291-start-vm

## Context

- The repo already has a proven start-time machinery (built by NIN-273,
  D-004/D-005): `scripts/proxy.sh` (`marker`/`ensure [--wait]`/`sync-env`/
  `status`/`stop`), the guest converge tool
  `/usr/local/sbin/nine-lima-proxy-converge`, and create-vm's ordering
  (validate → render → marker → supervisor → `limactl start` → converge →
  sync-env). start-vm must **wrap** this, not duplicate it.
- The marker `~/lima-shared/.proxy-state` is the single source of truth
  for proxy state and is GLOBAL across VMs (D-004): one host-wide relay
  (7891) serves every VM.
- Issue Decision (2026-12-02): prefer a lima-cli subcommand if that is how
  other VM commands ship; `--proxy` is the only switch; no auto-detect;
  start-vm is the documented way to start these VMs.

## Decision

### 1. Subcommand + script (matches the repo pattern)

`lima-cli start-vm` dispatches to a new `scripts/start-vm.sh`, exactly how
`create-vm` → `scripts/create-vm.sh` and `verify-vm` →
`scripts/verify-vm.sh` work. The CLI wrapper defaults the VM name to the
current folder name (same rule as every other lima-cli command); the
script itself requires the name as `$1`.

### 2. VM-missing → clear error pointing at create-vm (start ≠ create)

```
lima-cli start-vm no-such-vm --proxy 9999
→ ERROR: VM 'no-such-vm' does not exist — start-vm only starts existing VMs
   create it first: lima-cli create-vm no-such-vm [--proxy <port>]
   (exit 1, no marker write, no lima.yaml patch, no limactl call)
```

**Why not create-on-missing:** the acceptance criterion is "`start-vm
<name>` starts the named Lima VM without the user calling `limactl`
directly". For an *existing* VM the wrapper satisfies this literally. For
a *missing* VM, silently creating a 100GiB VM from a "start" command is a
surprise side effect with no resource flags, no skill install and no
verification — exactly create-vm's boundary (principle: boundary
discipline). The user still never types `limactl` either way: the error
names the one command to run. `limactl start <name>` itself would also
fail for an unknown instance, so erroring is the equivalent behavior —
with a better message.

### 3. Ordering: validate → check → side effects

```
parse args
  → validate --proxy (integer 1-65535, != 7891, no default/fallback)
      … invalid ⇒ exit 1 BEFORE anything else …
  → limactl present? VM exists? (read-only)
  → proxy.sh marker present <port> | absent     (flag only — never probed)
  → patch instance lima.yaml portForwards        (present: guestPort=N; absent: block removed)
  → background proxy.sh ensure --wait <vm>       (supervisor; absent exits at once)
  → limactl start <vm> --timeout 30m
  → supervisor lifecycle (TERM-if-alive / collect-exit-if-dead)
  → proxy.sh ensure <vm>                        (foreground idempotent re-check)
  → guest converge re-run + proxy.sh sync-env    (idempotent; clears stale config when absent)
```

Invalid ports can never reach the marker, the instance file or limactl —
"never half-configured" holds by construction. The validation regex is
character-identical to create-vm's (`^[1-9][0-9]{0,4}$`, ≤65535, ≠7891).

### 4. No auto-detect anywhere (D-005)

start-vm contains no `nc`, no `curl` probe, no port scanning — grep
proof: the only matches for `nc|curl|7890|detect|probe` in the script are
prose in comments/echoes. The port comes exclusively from the flag; the
marker carries it to every downstream consumer. (Health-checking the port
the user explicitly specified stays inside `proxy.sh ensure` — that probes
the *user's* port to decide whether the path is up, not to decide *which*
port to use.)

### 5. Idempotency (principle: make operations idempotent)

- Same command twice: marker rewrite is a no-op semantically; `ensure`
  reports "tunnel already functional" without rebuilding (its
  kill+re-establish only runs when the data probe fails); converge is
  marker-driven and re-applying the same state changes nothing; sync-env
  only bounces the mux/user manager when they are actually stale. Result:
  one tunnel (pid file + `kill_vm_tunnels` also heal orphans), one relay.
- proxy → direct: marker `absent` → `ensure` stops this VM's tunnel and
  the host-wide relay → converge removes apt/profile.d//etc/environment
  proxy state → sync-env clears mux + user-manager env.
- direct → proxy: marker `present` + port → instance `lima.yaml`
  portForwards re-patched (or appended) → `ensure` re-establishes relay +
  tunnel → converge re-writes proxy config (with a functional wait) →
  sync-env re-sets env carriers.

### 6. Shared-host note (accepted, pre-existing)

An absent-marker start tears down the host-wide relay, which other VMs
share (D-004). This is create-vm's existing behavior, not new: the marker
is the global contract, and a VM started without `--proxy` means "direct
network" host-wide until a present-marker run restores the relay. The
proof on the shared machine follows the documented repair recipe
(marker present → ensure → status) immediately after the absent test.

## Alternatives rejected

- **Create-on-missing inside start-vm** — rejected: surprise 100GiB side
  effect from a "start" command; duplicates create-vm's boundary; the
  criteria are satisfied by starting existing VMs without limactl.
- **Auto-detect Clash on 7890 when the flag is absent** — rejected:
  Decision 2026-12-02 / D-005 explicitly forbid it (any listener on 7890
  would flip every VM into proxy mode silently).
- **A default port when `--proxy` is given no value** — rejected: same
  decision; missing value is an error.
- **Reusing `create-vm.sh` as the start path** (it already starts existing
  VMs) — rejected: create-vm drags in template install, skill download and
  verify, and its name says create; a separate start command is what the
  issue asks for and keeps the boundary honest.
- **Cloudflare Tunnel / stop-vm / delete-vm** — out of scope for this
  issue (Cloudflare explicitly excluded; remote access is Tailscale-only).

## Proof plan (principle: prove it works)

- Static: `bash -n`; grep proof of no auto-detect; invalid `--proxy`
  (`abc`/`0`/`65536`/`7891`/missing value) and VM-missing each exit non-zero
  with a clear message and ZERO change to marker / `limactl list` /
  template / instance `lima.yaml`.
- Live on `nin273-proof` (expendable): stopped→started with
  `--proxy 9999` (marker present, `proxy.sh status` rc=0, guest
  `http_proxy=http://127.0.0.1:9999`, guest curl → 200, fixture log line
  count grows); idempotent re-run (second run reports already-functional,
  exactly one tunnel via `pgrep`); absent run LAST (marker absent, apt
  file + `/etc/environment` block gone, empty `http_proxy`, direct 200)
  followed IMMEDIATELY by the shared-state repair recipe (marker present
  9999 → `ensure for-verify` → `status for-verify` rc=0 → nc 9999/7890);
  then switch back to `--proxy 9999`. `for-verify` and the fixtures are
  never touched beyond that recipe; `nin273-proof` is not destroyed.
