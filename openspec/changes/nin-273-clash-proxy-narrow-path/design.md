# Design: nin-273-clash-proxy-narrow-path

## Context

- Host: macOS, Lima 2.3.0, `vmType: vz`, no Admin (project constraint),
  **no real Clash on this host** (verified) — proofs run against
  `dev-proxy-fixture.py` on a chosen port (Decision allows "real hosts or
  equivalent fixtures").
- Guest reaches the host only through limactl's user-mode NAT. The
  gateway `192.168.5.2` exists **inside the limactl process** — the host
  has no interface in `192.168.5.0/24` (verified: `ifconfig`, `netstat -rn`),
  so a host process cannot bind to the gateway IP.
- `networkOpts.hostLoopback: false` (supported on vz; builtin default is
  `true` since Lima v2.3) blocks guest → host loopback **and** the
  gateway path, and makes `propagateProxyEnv`-rewritten proxies
  unreachable (Lima docs state this explicitly).
- `pf` fencing requires an admin password (verified: `sudo: a password is
  required`) → rejected, violates no-Admin.
- Lima `portForwards` supports only guest→host direction for TCP;
  `reverse: true` is unix-socket-only (validated against Lima v2.3.0
  `validate.go`).

## Decision: narrow path = SSH remote forward through a filtering relay

```
host                                            guest
┌────────────────────────────────────────┐      ┌──────────────────────────────┐
│ Clash 127.0.0.1:<port>                │      │ sshd ← ssh -R (dedicated,    │
│    ▲    (<port> = --proxy value)       │      │  ControlPath=none)           │
│    │ filter: public targets only      │◄─────│ 127.0.0.1:<port> (listener,  │
│ relay 127.0.0.1:7891 (proxy-relay.py) │      │   guest loopback only)       │
│    ▲                                  │      │   ▲ apt/npm/curl env → here  │
│    │ ssh -R targets the RELAY         │      └──────────────────────────────┘
│ NO non-loopback host listener         │
│ NO gateway path (hostLoopback=false)  │
└────────────────────────────────────────┘
```

**Why the relay exists (added during apply — SSRF fence):** an HTTP proxy
lets the CLIENT choose the proxy's connect target. Without a filter a
compromised guest could send `CONNECT 127.0.0.1:22` /
`GET http://10.x.x.x/` through Clash and pivot back into host loopback /
LAN — reopening exactly what `hostLoopback: false` closes and violating
the Decision's "only the specified proxy port is reachable". `proxy-relay.py` rejects
loopback/private/link-local/CGNAT/blocked-name targets (hostnames are
resolved; all answers must be public), then pipes bytes unchanged to
Clash. Unit-tested: 19/19 cases (loopback GET/CONNECT, gateway IP, AWS
metadata, v6 link-local, `.local`, origin-form, unknown methods → rejected;
public hosts → allowed).

**Why the supervisor exists (added during apply — first-boot session
kill):** Lima's `boot.Linux/07-etc-environment.sh` runs
`loginctl terminate-user` on first boot when `/etc/environment` changes,
killing ALL user sessions — observed killing the tunnel's sshd session
(SIGTERM) ~11s into boot (`sshd@6` deactivated, journal correlation).
The guest's converge waits for the tunnel, so `proxy.sh ensure --wait`
now supervises after establishing: it re-establishes on loss until
create-vm terminates it after `limactl start` returns. The tunnel itself
is a `nohup ssh` that outlives the supervisor (verified).

Why this beats the alternatives:

| Option | Verdict |
|---|---|
| hostLoopback=true + pf fence | Rejected: needs Admin; Decision forbids keeping full loopback |
| hostLoopback=true + guest nftables fence | Rejected: guest root (passwordless sudo, F-08) deletes the fence — useless against the compromised-guest threat |
| Bind relay to gateway IP | Impossible: no host interface owns 192.168.5.2 (verified `ifconfig`/`netstat`) |
| Bind relay to host LAN IP | Rejected: exposed to LAN (Decision 3) |
| Lima managed network (vmnet) relay | Rejected: socket_vmnet needs root install (no-Admin) |
| `propagateProxyEnv` native path | Rejected: rewrites to gateway address, unreachable when hlb=false |
| **ssh -R → filtering relay → Clash** | **Chosen**: host-controlled fence, loopback-only at every hop, no Admin, proven |

## Components

### 1. Host helper — `scripts/proxy.sh` + `scripts/proxy-relay.py` (new)

`proxy.sh` subcommands (all idempotent, `principle-make-operations-idempotent`):

- `marker <present|absent> [port]` — write
  `~/lima-shared/.proxy-state` (`present` + `port=<N>` / `absent` +
  timestamp), validating the port (1–65535, 7891 reserved for the relay).
  Called **only** from create-vm/start-vm with the `--proxy` value, before
  `limactl start` so boot scripts see fresh state. **No probe of any port
  exists** (the original `detect`/`nc -z 7890` was removed per Decision
  2026-12-02); `ensure`/`sync-env` hard-error on a missing marker instead
  of detecting.
- `ensure [--wait] <vm>` —
  - `absent` → tear down tunnel + relay, return (direct network).
  - `present` → anti-leak gate FIRST (hard error if the marker's
    user-specified port is down — never
    leave the guest thinking it has a proxy), start the **filtering relay**
    (host-wide singleton, loopback-only, upstream = marker port, pid
    `~/.lima/nine-lima-proxy-relay.pid`, log
    `~/.lima/nine-lima-proxy-relay.log`; auto-restarts when the marker
    port changed), bounded wait for
    ssh.config+sshd (only with `--wait`, `WAIT_TIMEOUT=1200s` to cover
    image download), then establish a **dedicated** detached SSH session
    (`ControlPath=none`, `-N -R 127.0.0.1:<port>:127.0.0.1:7891` — targets
    the RELAY, `ExitOnForwardFailure=yes`, keepalives), per-VM pid file
    `~/.lima/<vm>/nine-lima-proxy.pid`, confirmed by a **data probe**
    (absolute-form HTTP through guest listener → relay → Clash).
  - `--wait` additionally **supervises**: every 5s check pid+data probe;
    on loss → tear down, re-establish (with Clash-up re-check). Runs until
    create-vm TERMs it. Rationale: first-boot `terminate-user` kills the
    session (see Decision).
  - `tunnel_alive` verifies the pid is genuinely our `ssh -R` command line
    (pid-recycling guard); `kill_vm_tunnels` kills by pgrep pattern
    anchored on the fixed relay side (port-agnostic — heals pid-file/holder
    desync and stale old-port tunnels after a marker port change — an
    orphan tunnel was
    observed hiding behind a stale pid file during apply).
- `status <vm>` — report (present → four-level: host Clash / relay /
  tunnel pid /
  guest data probe, port from marker). Data-level probes throughout: sshd
  accepts TCP to a
  forward even when the host side is dead, so connect-level probes
  false-positive (observed experimentally).
- `sync-env <vm>` — converge the two long-lived env carriers to the
  marker (added during apply — proof run #2 found both stale after
  converge rewrote `/etc/environment`):
  1. **limactl's ControlMaster mux** freezes each session's env at connect
     time (pam_env runs once per connection), so every later
     `limactl shell` inherited the OLD value — observed: fresh ssh saw 0
     proxy vars while the mux served 6 → curl inside `limactl shell`
     chased the dead `127.0.0.1:7890` and verify's direct-outbound check
     failed with 000 even though all config files were already clean.
     sync-env compares mux env vs a fresh (ControlPath=none) session and
     bounces the master (`ssh -O exit`) only when they differ — idempotent,
     and the dedicated tunnel is unaffected (it never rides the mux).
  2. **systemd --user manager env** (inherited by user services):
     set when present / unset when absent; proof run #2 observed
     `unset-environment` returning 0 while the values instantly came back
     on the long-lived manager — fallback restarts `user@.service`, which
     was proven to clear them (fresh start reads only the clean
     environment.d).
  Ground truth first: a fresh session must already match the marker,
  otherwise guest config files are not converged (error, don't bounce).
- `stop <vm>` — kill all dedicated tunnels + best-effort mux cancel.

`proxy-relay.py` — SSRF fence (see Decision). `dev-proxy-fixture.py` —
TEST-ONLY Clash stand-in (absolute-form + CONNECT + logging) shipped so a
reviewer can rerun the proof on a Clash-less host.

Marker path inside the guest is derived from `/etc/fstab` (cloud-init's
mounts module writes the virtiofs entry during init stage, always before
provisioning runs): `{{.Home}}` in guest script/content context renders as
the **GUEST** home (`/home/lima.guest`) — the first proof run caught that
bug (marker written to the wrong path → anti-leak hard-fail, exactly as
designed).

### 2. Template — `templates/hardened.yaml`

```yaml
networkOpts:
  hostLoopback: false          # kills F-05 paths 3-5
propagateProxyEnv: false       # host env proxies must not rewrite to gateway
portForwards:                  # RENDERED per --proxy by create-vm
  - guestPort: __NIN273_PROXY_PORT__
    ignore: true               # never auto-forward the guest tunnel
                                # listener onto the host's proxy port
                                # (absent → whole block removed)
upgradePackages: false         # cloud-init apt runs BEFORE our converge in
                               # final stage = first-boot leak; apt moves
                               # into system provision, post-converge
```

Provision stages (marker-driven, idempotent, run every boot in Lima's
order: dependency → data → yq → system → user):

- **dependency** with `skipDefaultDependencyResolution: true`: makes Lima's
  `30-install-packages.sh` skip its default apt entirely — that apt runs
  BEFORE our converge and would leak direct on first boot. Zero loss for
  this template (virtiofs → no sshfs; containerd off → no iptables/uidmap;
  rsync preinstalled in the Ubuntu cloud image).
- **data**: writes `/usr/local/sbin/nine-lima-proxy-converge` (root, 0755)
  — the single source of truth for convergence, re-runnable by hand and by
  create-vm on a RUNNING VM (marker changes converge without a reboot).
- **system**: runs the converge tool FIRST, then apt on the single
  configured path (retry only, never direct-fallback), then
  `apt-get upgrade` (replaces `upgradePackages`).
- **user**: npm/pip with marker-based proxy env; sudo strips env, so npm
  gets `sudo env http_proxy=…` explicitly when present (plain sudo when
  absent — never empty proxy vars).

The converge tool:
- `present` → read `port=` from the marker (missing/invalid → anti-leak
  hard-fail, never a guessed port) and write proxy-only config:
  `/etc/apt/apt.conf.d/99-nine-lima-proxy`,
  `/etc/profile.d/99-nine-lima-proxy.sh`, and a `#NIN273-PROXY-*` block in
  `/etc/environment` (PAM delivers it to `limactl shell`, scp, sudo -i
  sessions); then **bounded wait (~180s) for a functional path**
  (absolute-form HTTP guest→tunnel→relay→Clash; any HTTP response = up);
  hard-fail anti-leak on timeout.
- `absent` → remove all three (converges present→absent transitions on a
  running VM).
- `missing` → hard-fail anti-leak (create-vm/start-vm was never run —
  there is no auto-detect).

### 3. Wiring — `scripts/create-vm.sh`, `bin/lima-cli`

1. parse + validate `--proxy <port>` (1–65535 integer; invalid → clear
   error, **no default/fallback**, before any side effect) →
2. render the template (`__NIN273_PROXY_PORT__` → port; no flag → remove
   the portForwards block) + `limactl template validate` →
3. `proxy.sh marker present <port>|absent` (+ patch an existing instance
   `lima.yaml`'s portForwards — instance files are resolved copies, the
   template edit alone doesn't reach them) →
4. background `proxy.sh ensure --wait <vm>` (supervisor; waits for ssh,
   establishes, keeps alive through boot) →
5. `limactl start` →
6. supervisor lifecycle: still running → TERM it (tunnel survives, nohup);
   already exited → collect status (absent=0 pass / error≠0 fail loud) →
7. foreground `proxy.sh ensure <vm>` (idempotent re-check/repair) →
8. run the guest converge tool via `limactl shell` (covers marker changes
   on an already-running VM; skipped with a note for old-template VMs) →
8.5 `proxy.sh sync-env <vm>` (same branch as converge): bounce a stale
   ControlMaster + converge systemd user-manager env — MUST run before the
   skill download, because the skill download rides `limactl shell` and a
   stale mux would send curl after the dead proxy (proof run #2) →
9. free-tts skill download — **no unset-proxy fallback** (curl inherits
   proxy from `/etc/environment` when present; failure is loud) →
10. `verify-vm.sh` (includes the new proxy section).

`lima-cli proxy status|ensure|stop|sync-env` exposes repair for
mid-session tunnel death (marker writing is create/start-scoped per
Requirements; mid-session proxy toggles need `recreate with/without
--proxy` or a restart — documented) and for
stale env carriers after a manual converge.

### 4. Verification — `scripts/verify-vm.sh` (new section 6)

- posture: effective `lima.yaml` must have `hostLoopback: false`
  (old-template VMs → whole section SKIPs with a recreate hint);
- marker state + four-level path status via `proxy.sh status`;
- guest config presence/absence triad (apt conf / profile.d /
  `/etc/environment` block) matching the marker; direct curl 200 when
  absent;
- env carriers matching the marker: `limactl shell` session http_proxy and
  systemd user-manager proxy vars (stale → fail with a `sync-env` hint);
- isolation canaries:
  - **A** guest → `host.lima.internal:<ssh-forward-port>` must return 000
    (the SSH forward is a real host loopback service; old template would
    return an SSH banner) — proves the gateway path is dead;
  - **B** guest → forced through proxy (`--noproxy ""`) to
    `127.0.0.1:<ssh-forward-port>` must get **403 from the relay** and
    never an SSH banner — proves the SSRF fence (a broken fence would let
    Clash dial through and return the banner);
  - **C** guest → host LAN IP:<marker-port> must be refused (absent →
    probe skipped) + host `lsof` shows
    <marker-port>/7891 bound to `127.0.0.1` only — not LAN-exposed.

### 5. Docs

- `guides/02`: hardening snippet flips to `hostLoopback: false`.
- `guides/05`: Clash-unlock-via-hostLoopback scenario replaced by the
  proxy tunnel; VM↔VM table (host.lima.internal) marked removed —
  **isolation wins per Decision 5**; flagged for reviewer in the issue.
- `dev/docs/tech.md` + `decisions.md` (D-004: narrow path choice, relay,
  supervisor, VM↔VM removal, propagateProxyEnv off, upgradePackages off).

## Proof matrix (acceptance criteria)

Path A (`--proxy <port>` given — **fixture**: `dev-proxy-fixture.py` on host
`127.0.0.1:<port>` (proof uses a NON-default port, e.g. 9999, to prove the
value flows from the flag), allowed by Decision "real hosts or equivalent
fixtures"; real Clash absent on this host):

1. apt/npm/curl requests arrive at the fixture log — **no direct attempt**:
   stop the fixture → `apt-get update` in the guest FAILS (proves
   proxy-only config, no direct fallback; error names `<port>`), restart →
   succeeds.
2. Anti-leak: marker present + proxy down → `proxy.sh ensure` hard-errors
   BEFORE starting relay/tunnel (no leftovers), converge hard-fails.
3. Isolation with tunnel UP: canary A (gateway)000, canary B (SSRF fence
   403, no banner), canary C (LAN refused + loopback-only binds).
4. First-boot session kill survived: create log shows supervisor
   "tunnel lost — re-establishing" (or converge passed despite
   `terminate-user`), provisioning completes.

Path B (no `--proxy`): marker `absent` **even with a listener up on any
port** (no-detect negative: zero probe traffic to it) → ensure tears down
tunnel+relay → converge removes all proxy config → direct curl 200, zero
stale files/env.

Flag validation: `--proxy abc|0|65536|7891` → clear error, no side
effects (no marker write, no VM change).

Idempotency: `ensure` twice → no-op; `create-vm` on an existing VM twice →
converge re-run converges to same state; reboot → converge re-converges.

## Risks / notes

- Mid-session tunnel death → `verify-vm` detects, `lima-cli proxy ensure`
  repairs (marker writing is create/start-scoped per Requirements;
  documented).
- First-boot converge waits up to ~180s for the tunnel; timeout is a hard
  provisioning error (loud, not leaky). Supervisor normally re-establishes
  within ~10s of the `terminate-user` kill.
- DNS rebinding residual (relay resolves hostnames then Clash re-resolves):
  needs attacker-controlled DNS; accepted Low, documented in D-004.
- `opencode serve --service` inherits env from its launcher: restart needed
  after proxy config changes — coordination point for NIN-275, not solved
  here. (Also: guest env vars are honored only by apps that read them;
  full egress enforcement would need guest firewall = NIN-264 scope.)
- snapd/apt timer first-boot race: a background timer firing in the
  seconds before converge writes config could go direct (VPN-needed hosts:
  fails not leaks; privacy hosts: low-bandwidth metadata). Documented
  residual, not engineered around.
- Raw `limactl start` (bypassing lima-cli) with marker present and no
  tunnel: converge hard-fails after its wait (anti-leak), cloud-init
  reports error; recovery = `lima-cli create-vm <name>` (runs ensure +
  converge). Documented: always start via lima-cli.
- Existing VMs (e.g. `wallstreet`) keep their old `lima.yaml`
  (`hostLoopback: true`) until recreated — drift tracked by NIN-280.
