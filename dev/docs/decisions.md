# nine-lima — Decision Log

Append-only. Newest last. Format: `D-NNN`, date, decision, rationale,
alternatives rejected, related issues.

---

## D-001 — 2026-12-01 — Work through the Linear project with per-issue OpenSpec flow

**Decision:** Each issue in the "Nine Lima enhancement" project is handled
with the full OpenSpec cycle (explore → propose → apply → archive), one issue
at a time, with plan/result comments posted on the issue using `[TAG]` prefixes
(`[PLAN]`, `[QUESTIONS]`, `[BLOCKER]`, `[SUCCESS]`, `[ERROR]`), and the issue
status kept in sync with real progress.

**Rationale:** Reviewer traceability: plan visible before work, outcome
visible after, status reflects reality.

**Alternatives rejected:** One big explore for the whole project (rejected:
loses per-task focus, hard to review); working silently and reporting only at
the end (rejected: no intermediate checkpoints).

**Related:** project-wide practice, set by project owner.

## D-002 — 2026-12-01 — Documentation lives in `dev/docs/`

**Decision:** Technical overview (`tech.md`) and decision log (`decisions.md`)
are kept in `dev/docs/` on `dev/enhancement`, updated as issues complete.
Audit reports and other per-issue deliverables are separate `.md` files in the
same folder, linked from `tech.md`.

**Rationale:** Reviewers need a single place to follow state without reading
code; keeping it on the working branch keeps it versioned with the work.

**Related:** project-wide practice, set by project owner.

## D-003 — 2026-12-01 — Audit gap dispositions (NIN-263 review)

**Decision:** The five gaps called out by the NIN-263 audit are scoped as
follows (reviewer ruling, GrokBot同學, 2026-12-01):

1. Skill-download integrity (F-01) → folded into **NIN-279**.
2. Template three-way drift check (F-02) → **new sibling issue under
   NIN-260** (owner confirmed 2026-12-01): warn/fail when a running VM's
   `lima.yaml` differs from the repo template. *(Realised as **NIN-280**;
   detection implemented 2026-12-02 — read-only
   `scripts/check-template-drift.sh` / `lima-cli check-drift` +
   `verify-vm.sh` section 7, expected render normalised against the
   marker port. Residual: `wallstreet` stale-template recreate pending
   owner decision.)*
3. Docs/verify consistency (F-16) → ~~folded into **NIN-279 +
   `verify-vm.sh`**~~ **corrected per review 2026-12-01, applied
   2026-12-02**: the guides-vs-reality contradiction about
   `hostLoopback: false` belongs with **NIN-273** (intended network end
   state) and **NIN-264** (verify must enforce the posture, not print it).
   **NIN-279 keeps only**: remove free-tts/edge-tts, update `verify-vm.sh`
   so it no longer requires them (F-13), and skill-download pinning (F-01).
4. Detection/monitoring (F-18) → **deferred residual risk**, no issue.
5. Lima pin widening (F-03) → **accepted residual risk**, documented under
   **NIN-269**; revisit only if the pin proves unsafe.

**Rationale:** Avoid issue sprawl while keeping every finding owned; only
drift-checking earned a new issue because it needs a runnable check that no
existing issue covers.

**Alternatives rejected:** five new issues (rejected: sprawl, four of five
are already inside sibling scope); dropping gaps 4/5 silently (rejected:
audit must keep them visible as residual risk).

**Related:** NIN-263, NIN-279, NIN-269, NIN-260.

## D-004 — 2026-12-02 — Clash proxy via narrow ssh path (NIN-273)

**Decision:** Reach the host Clash proxy (`127.0.0.1:7890`) through a
single narrow path instead of `hostLoopback: true`:

```
guest 127.0.0.1:7890 (loopback-only listener)
  --ssh -R (dedicated, ControlPath=none)--> host relay 127.0.0.1:7891
  (proxy-relay.py SSRF fence: public targets only) --> Clash 127.0.0.1:7890
```

Supporting choices made while implementing:

1. **Filtering relay (SSRF fence)** — an HTTP proxy lets the client pick
   the connect target; without a filter a compromised guest could pivot
   back into host loopback/LAN through Clash. The relay rejects
   loopback/private/link-local/CGNAT/unknown-host targets (unit-tested
   19/19).
2. **Supervisor in `proxy.sh ensure --wait`** — Lima's first-boot
   `07-etc-environment.sh` runs `loginctl terminate-user`, killing the
   tunnel's sshd session ~11s into boot; the supervisor re-establishes
   until create-vm TERMs it (tunnel itself is `nohup`, survives).
3. **VM↔VM `hostLoopback` unlock removed** (guides/05 table retired) —
   isolation wins over the guest↔guest convenience (F-05/Decision 5);
   canary A proves `host.lima.internal` is 000.
4. **`upgradePackages: false`** — cloud-init's apt ran before proxy
   converge (direct-first window on first boot); apt moved into the
   system stage, post-converge, single-path with retry-only.
5. **`sync-env`** (design delta from proof) — converge rewrites
   `/etc/environment`, but two carriers keep the old env: limactl's
   ControlMaster (session env frozen at connect; stale mux made
   `limactl shell` chase the dead proxy) and the systemd user manager
   (`unset-environment` didn't stick on the long-lived manager → restart
   fallback). `create-vm` runs `proxy.sh sync-env` after converge, before
   the skill download.
6. **Residuals accepted:** DNS rebinding in the relay (needs
   attacker-controlled DNS — Low); snapd/apt timer first-boot race (fails,
   doesn't leak — documented); raw `limactl start` bypassing lima-cli with
   marker present hard-fails anti-leak after converge's wait — recovery is
   `lima-cli create-vm <name>` (always start via lima-cli).

**Alternatives rejected:** `hostLoopback: true` + pf fence (needs Admin —
violates no-Admin); `hostLoopback: true` + guest nftables (guest root
deletes the fence — F-08); relay on gateway IP (no host interface owns
192.168.5.2); relay on LAN IP (LAN-exposed — Decision 3); vmnet managed
network (socket_vmnet needs root); `propagateProxyEnv` native path
(rewrites to gateway address, unreachable with `hostLoopback: false`).

**Related:** NIN-273, NIN-264, NIN-267, NIN-271, NIN-280, NIN-269.

## D-005 — 2026-12-02 — Proxy port comes only from `--proxy`, never auto-detected

**Decision:** The narrow proxy path's port is exclusively user-specified via
`create-vm --proxy <port>` / `start-vm --proxy <port>` (integer 1–65535,
port 7891 reserved for the SSRF relay). No probing of 7890 or any other
port, no default, no fallback — anywhere in create/start/templates:

- `proxy.sh detect` (the `nc -z 127.0.0.1 7890` probe) is **removed**;
  replaced by `proxy.sh marker <present|absent> [port]`, called only from
  create-vm/start-vm with the flag value.
- The marker stores `port=<N>` alongside `present`; every consumer (relay
  upstream, `ssh -R` guest listener, tunnel probe, converge's `PROXY_URL`,
  sync-env's expected env, verify's guest URL + canary C) reads it from
  there. `marker=present` without a valid port hard-fails anti-leak.
- The template's `portForwards: guestPort` is rendered per invocation
  (`__NIN273_PROXY_PORT__` placeholder); absent → block removed. Existing
  instances get their `lima.yaml` patched before `limactl start`.
- Without `--proxy` the marker is `absent`: direct outbound, all proxy
  config removed (no stale state).

**Rationale:** Issue Decision (2026-12-02) on NIN-273: auto-detection makes
the guest's outbound path depend on a silent host-side probe (a listener on
7890 — any process, not just Clash — would flip every VM into proxy mode);
an explicit flag makes the path auditable and matches NIN-291's
`start-vm --proxy <port>` contract (invalid port → clear failure, never a
default).

**Alternatives rejected:** keep `detect` with a port flag override
(rejected: probe still decides when the flag is absent — violates "no
auto-detect"); fixed guest-local listener port with only the host target
parameterized (rejected: guest env would show a port the user never asked
for; Lima would still auto-forward the fixed guest port to the host same
port unless ignored — same rendering problem, less honest state).

**Related:** NIN-273, NIN-291, D-004.

## D-006 — 2026-12-02 — Block guest LAN output in the existing nftables table (NIN-271)

**Decision:** Extend the NIN-270 `inet nine_lima_tailscale` output table with
private-destination sets. Reject NEW/untracked non-loopback output to RFC1918,
IPv4 loopback/link-local/benchmark ranges, IPv6 ULA, and IPv6 link-local. Keep
NIN-270's peer CIDRs and Quad100 behavior unchanged, allow guest `lo`, and
permit only TCP/UDP port 53 to Lima's fixed `192.168.5.2` resolver gateway,
plus IPv6 neighbor-discovery/MLD control messages.

Destination matching is required because a private target can be reached
through the default user-mode NAT path or a Tailscale subnet route. Established
replies remain allowed by the base-chain default policy, preserving inbound
same-account access. DHCP/IPv6 control traffic remains outside the explicit
service matches. The policy is not a public-egress default deny, and it adds no
input/public-exposure rule; those remain separate concerns (NIN-264/NIN-272).

**Alternatives rejected:** matching only `tailscale0` (misses direct NAT);
rejecting all private output including `lo` (breaks the NIN-273 proxy listener);
blocking established replies (breaks allowed inbound access); a second table
(ambiguous ordering); broad default-deny egress (outside NIN-271 and breaks
permitted public paths).

**Related:** NIN-270, NIN-271, NIN-272, NIN-273, D-004, F-04, F-05, F-24.

## D-007 — 2026-12-02 — Deny public ingress in the existing firewall and reset Tailscale public proxies (NIN-272)

**Decision:** Extend `inet nine_lima_tailscale` with INPUT and FORWARD base chains
whose policies are `drop`. Preserve only loopback, conntrack replies, the narrow
Lima gateway SSH path (`192.168.5.2` to guest TCP/22), required DHCP/IPv6
control traffic, and same-account Tailscale IPv4/IPv6 peer sources arriving on
`tailscale0`. Keep ordinary Lima networking at `networks: []`; the only explicit
port-forward declaration may be NIN-273's `ignore: true` proxy-port exception.

Tailscale Serve and Funnel are reconciled as a hard policy: run `reset` whenever
`tailscaled` starts and immediately after keyed authentication. An
unauthenticated backend is accepted because no public HTTPS proxy endpoint can
operate until Tailscale is running and authenticated. The reconciler clears
proxy endpoint state, not login state. A root operator who later enables
Serve/Funnel must expect the next daemon start or keyed auth to remove it.

Firewall interface acceptance is not used to authorize Funnel. Funnel traffic
can terminate through a local Tailscale proxy or guest loopback, so persisted
Serve/Funnel state is removed directly. Same-account direct peer access remains
available for NIN-275 without a public proxy.

**Alternatives rejected:** relying on package defaults (persisted config can
survive); allowing all user-mode NAT ingress because services bind wildcard
addresses; introducing a second INPUT firewall; forwarding all `tailscale0`
sources without peer-CIDR checks; publishing Cloudflare Tunnel or any equivalent
public tunnel.

**Related:** NIN-266, NIN-270, NIN-271, NIN-272, NIN-273, NIN-275.

## D-008 — 2026-12-02 — Managed OpenCode behind an authenticated tailnet gateway (NIN-275)

**Decision:** Install `@opencode/cli` unpinned at build time and run `opencode
serve --service` as a systemd user service. OpenCode v2 fixes the backend HTTP
Basic username to `opencode`, so its managed listener stays on `127.0.0.1` and a
minimal Node gateway enforces the create-time username/password on the
user-selected port. The gateway binds `0.0.0.0` only inside the guest; the
existing NIN-272 INPUT policy is the sole network authority and permits fresh
application ingress only from peer CIDRs on `tailscale0`. No Lima forwarding,
Tailscale Serve/Funnel, OpenTunnel, or Cloudflare tunnel is created.

Password input is required on stdin and persisted only in user-owned mode-0600
configuration necessary for restart. Username/port are validated with the
password before side effects. `proxy.sh sync-env` remains marker-authoritative
and restarts already-configured OpenCode units after converging the systemd user
manager environment. A real same-account tailnet positive and public negative
remain human proof gates when no Tailscale key is available.

**Alternatives rejected:** direct wildcard OpenCode binding (cannot customize
upstream Basic username and broadens the application endpoint); Tailscale
Serve/Funnel (public-proxy risk and contradicts NIN-272); Lima host forwarding
(host-side exposure); standalone `opencode serve` (not the requested managed
service mode).

**Related:** NIN-268, NIN-270, NIN-271, NIN-272, NIN-273, NIN-275.

## D-009 — 2026-12-03 — Verify access controls as one composite boundary (NIN-264)

**Decision:** The access controls shipped by NIN-265, NIN-266, NIN-270, NIN-271,
NIN-272, and NIN-275 are treated as one acceptance boundary. `verify-vm.sh`
SHALL fail when `hostLoopback` is not explicitly false, prove the host's
`limactl` SSH command path, exercise a guest-wide listener through both loopback
and a transient synthetic public-style network namespace, and retain the
existing authenticated OpenCode and proxy-path checks. The transient probe is
removed by a trap and does not become a resident service or firewall exception.

The existing OpenCode systemd integration also assumed Linux UID 1000+ when
resolving the guest account. Lima preserved UID 502 on a current image, so
lingering and the configured services could not start. The resolver now accepts
ordinary UIDs from 500 with an interactive `/home` account; this is integration
glue, not a new authentication or identity implementation.

Configuration inspection remains useful but is not sufficient: the wildcard
listener test must show that ordinary non-loopback ingress is actually dropped
while local access remains. OpenCode credentials are still caller-supplied at
create time, mode-0600 in the guest, and absent from service command lines; the
verifier rejects known placeholder values rather than introducing a repository
default. A Tailscale peer identity cannot be synthesized, so a real authenticated
same-account positive plus independent public-negative remains one exact human
proof gate. No automated result may mark that gate complete.

**Alternatives rejected:** duplicating firewall or service code in NIN-264;
inferring effective reachability solely from nftables text; adding a public
tunnel for testing; or claiming a real tailnet peer result from synthetic
interfaces.

**Related:** NIN-264, D-006, D-007, D-008, F-16, F-17.

## D-010 — 2026-12-03 — Point-in-time VM freshness with security-only unattended APT (NIN-269)

**Decision:** Hardened VMs converge to current candidates from configured
signed APT repositories at build/re-provision time, after the NIN-273 proxy path
is functional. The operation is `apt-get dist-upgrade`; failures, package holds,
or residual simulated package changes prevent a ready result. The VM also
installs `unattended-upgrades` and enables its daily timers for Ubuntu security
and ESM security origins only. It does not configure ordinary-release
unattended upgrades, package pins/holds, automatic removals, silent downgrades,
or automatic reboot. A `/var/run/reboot-required` marker is reported for an
operator-controlled restart.

Non-APT build artifacts are different: global npm OpenCode/TypeScript are
resolved latest at provision time, while cloned source tools are refreshed only
by the explicit rebuild/re-provision path. No background `npm update` or live
verification-side upgrade is permitted. `lima-cli verify-vm <name>
--freshness-only` performs a read-only point-in-time check (APT index age,
holds, simulated all/security candidates, unattended policy/timers/dry run,
reboot state, npm latest match, and tool versions). Its result is not a promise
that the VM has or will forever have zero CVEs: it can only report currently
advertised package state and installed-version comparisons. Repository/network
failures are failures, not success by omission.

Operators keep an existing VM current by re-provisioning/recreating from the
current branch, running the freshness command, and scheduling any required
restart. This explicit path is required for npm/source changes and template
changes that did not converge into an already-running VM. The disposable proof
path is preferred over destructively upgrading the live interactive VM.

**Alternatives rejected:** claiming “up to date” solely because an upgrade
command ran; automatic live npm updates; automatic reboot (contradicts D-004's
controlled lifecycle); broad unattended ordinary-repository upgrades; package
pins/holds that can quietly retain stale software; a permanent zero-CVE claim.

**Related:** NIN-269, D-004, D-003, F-09, F-03.

## D-011 — 2026-12-03 — Dynamic runtime-user finalization, `/etc/environment` proxy purge, and full 1..65535 port-forward suppression

**Decision:** Address three real-world host/multi-VM edge cases cleanly:

1. **Dynamic runtime user resolution (NIN-268 re-review):** Lima's default guest username equals the macOS username when lowercase-valid (e.g. `magicfuture`), falling back to `lima` only when the host username is invalid (e.g. uppercase `IMTCRS`). Root helpers (`/usr/local/sbin/nine-lima-runtime-user`, `nine-lima-build-evidence`, `nine-lima-runtime-finalizer`, and `mode: system` lingering/env convergence) now resolve the runtime user dynamically from `LIMA_CIDATA_USER` in `/mnt/lima-cidata/cidata.env` with a `getent passwd` non-root interactive fallback. The finalizer strips all non-root `NOPASSWD` and runtime-user sudoers grants, runs live `runuser -u "$RUNTIME_USER" -- sudo -n true/-l/id` negative self-checks before recording `status=finalized`, and records `runtime_user=$RUNTIME_USER` (verified against `id -un` by `verify-vm.sh` and `compromise-guest.sh`).
2. **Purge Lima `07-etc-environment.sh` System Proxy injection:** Lima 2.3.0 writes macOS System Proxy settings (`192.168.5.2:*`) into `/etc/environment` on every boot even with `propagateProxyEnv: false`. `nine-lima-proxy-converge` now strips all proxy assignments outside `#NIN273-PROXY-START..END` from `/etc/environment` on every boot (both `present` and `absent`), and `systemctl --user daemon-reload` runs before `set-environment`/`unset-environment` so user-environment generators drop any early-boot generator vars.
3. **Static `portForwards` `1..65535` `proto: any` `ignore: true` (`guestIP: "0.0.0.0"`, `guestIPMustBeZero: false`):** Replaces the single-port `__NIN273_PROXY_PORT__` placeholder with Lima's full-interface, full-range ignore rule (`guestIP: "0.0.0.0"`, `guestIPMustBeZero: false`, `guestPortRange: [1, 65535]`, `proto: any`, `ignore: true`). Omitting `guestIP` in Lima 2.3.0 defaults to `127.0.0.1` and still lets `0.0.0.0` / `[::]` listeners (such as `tailscaled` UDP `41641` and OpenCode TCP `4400`) auto-forward; adding `guestIP: "0.0.0.0"` + `guestIPMustBeZero: false` disables all guest->host TCP/UDP auto-forwarding except SSH across all bind addresses, eliminating multi-VM `127.0.0.1:41641` UDP and OpenCode TCP port collisions while protecting the dedicated `ssh -R` guest proxy listener and allowing `limactl template validate templates/hardened.yaml` directly without placeholder rendering.

**Related:** NIN-268, NIN-267, NIN-272, NIN-273, NIN-280, NIN-291.

## D-012 — 2026-12-03 — Host-controlled Tailscale authentication for finalized VMs without `--operator` or runtime `sudo`

**Decision:** Adopt Option 1 (host-controlled via `lima-cli tailscale <login|auth-key|status>`, with NO `tailscale set --operator` and NO runtime `sudo` inside the guest) so finalized VMs created without `--tailscale-auth-key-*` can authenticate Tailscale later without weakening NIN-267/NIN-268/NIN-272 containment:

1. **Guest daemon stays root-locked:** Every boot runs `tailscale set --operator="" --ssh=false --accept-routes=false`. A compromised runtime user or agent inside the VM still cannot invoke `tailscale up`, `tailscale down`, `tailscale set --ssh`, `tailscale funnel`, `tailscale serve`, or `tailscale logout` (asserted in `verify-vm.sh` and `compromise-guest.sh`).
2. **Interactive browser login (`lima-cli tailscale login`):** Reboots an existing finalized VM with a one-shot non-secret cidata param (`NINE_LIMA_TS_ACTION=login`, stripped from `lima.yaml` immediately after `limactl start`). During `mode: system`, root launches a bounded 10-minute transient unit (`nine-lima-tailscale-login.service`) running `tailscale up --reset --accept-routes=false --ssh=false --qr=false --timeout=10m` followed by `nine-lima-tailscale-no-public`, allowing cloud-init and finalization to finish promptly while the Mac host reads and prints the live `https://login.tailscale.com/...` `AuthURL` from `tailscale status --json`.
3. **One-shot 256-bit token-gated key handoff (`lima-cli tailscale auth-key`, plus `start-vm` / `create-vm` on existing finalized VMs):** Host generates a single-use 256-bit random token, places only `SHA256(token)` transiently in `lima.yaml` (removed right after `limactl start`), and streams `TOKEN\nKEY\n` from a background host feeder to `/run/nine-lima-ts-handoff.sock` (`0666` for at most 45s during `mode: system` before finalization). Root verifies `SHA256(token)` with `hmac.compare_digest` (ignoring any unauthenticated guest write), immediately closes and unlinks `/run/nine-lima-ts-handoff.sock`, invokes `nine-lima-tailscale-auth --boot-handoff` (`0600` `/run` temp file + zero-wipe), returns redacted status over the accepted stream, and always completes `nine-lima-build-evidence` + `nine-lima-runtime-finalizer`.

**Alternatives rejected:** `tailscale set --operator=$RUNTIME_USER` inside the guest (rejected: lets a compromised guest enable Funnel/Serve public exposure, Tailscale SSH, exit nodes, or logout); persistent root daemon/socket at runtime (rejected: creates a permanent runtime root attack surface violating NIN-268); forcing full VM deletion/recreation just to log into Tailscale (rejected: destroys developer workspace state unnecessarily).

**Related:** NIN-266, NIN-267, NIN-268, NIN-272, NIN-280, NIN-291.
