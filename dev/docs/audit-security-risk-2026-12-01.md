# Security and Risk Audit — nine-lima VM creation, configuration, app install and setup

- Date: 2026-12-01
- Branch audited: `dev/enhancement` (HEAD `e57f7fc`)
- Issue: [NIN-263](https://linear.app/nineai/issue/NIN-263/)
- Evidence base: static reading of every file listed below **plus live probes
  against the real VM `wallstreet`** (built from the hardened template,
  Ubuntu 26.10, running on this host) and host-side inspection
  (`limactl`, `lsof`, `pf.conf`, macOS Application Firewall).
- Severity scale: Critical / High / Medium / Low / Info.

## Scope and evidence sources

| Area | Sources read | Live evidence |
|---|---|---|
| VM creation | `bin/lima-cli`, `scripts/create-vm.sh`, `scripts/install-lima.sh`, `scripts/build-and-deploy.sh` | deployed `~/.local/share/lima-cli/`, `limactl list` |
| VM configuration | `templates/hardened.yaml`, deployed `~/.lima/_templates/hardened.yaml`, `guides/01,02,05` | `~/.lima/wallstreet/lima.yaml`, guest probes |
| App install / setup | provisioning blocks in both templates, `scripts/verify-vm.sh`, `agents/lima-cli/SKILL.md` | guest package/credential/service inspection |
| Cross-cutting | all of the above | host `lsof`, `pf.conf`, firewall state, connectivity matrix |

---

## Trust boundaries (as observed)

```
 Internet1. [guest] --NAT outbound--> Internet          (allowed, proven 200)
2. [guest] --NAT outbound--> LAN neighbours            (ALLOWED — F-04)
3. [guest] --hostLoopback--> Mac 127.0.0.1 services    (ALLOWED — F-05)
4. [guest] --hostLoopback--> Mac LAN-IP services       (ALLOWED — F-05)
5. [guest A] --host fwd 127.0.0.1--> [guest B services](ALLOWED — F-05)
6. [host process] --> guest forwarded ports 127.0.0.1  (allowed, loopback only)
7. [guest] --> Mac filesystem outside ~/lima-shared    (BLOCKED, proven ro)
8. [LAN/internet] --> guest                            (BLOCKED: networks:[],
                                                        host forwards 127.0.0.1 only)
```

Trust boundaries that hold (positive controls, all proven this session):

- **B1 Inbound isolation**: `networks: []`; no host listener binds `0.0.0.0`
  (`lsof` empty for wildcard); all Lima forwards bound `127.0.0.1`
  (`127.0.0.1:57175/57176/49374`); macOS Application Firewall **enabled**.
- **B2 Filesystem**: `~/lima-shared` mounted `ro,relatime` (guest `mount`
  output); guest write to it fails; no home-dir mount, `~/.ssh` invisible.
- **B3 SSH**: random local port on `127.0.0.1`, `forwardAgent: false`,
  `loadDotSSHPubKeys: false` — confirmed in the live `lima.yaml`.
- **B4 Supply chain (Lima itself)**: `install-lima.sh` verifies SHA256
  against downloaded `SHA256SUMS` **and** a pinned hash for
  lima-2.3.0-Darwin-arm64 (F-03 note).
- **B5 No stored secrets in guest**: `gh` not authenticated, no `auth.json`,
  no `~/.netrc`, no token env vars (probes returned empty).

---

## Findings

### Area A — VM creation

#### F-01 — Third-party skill downloaded with no integrity verification
- **Severity: High** · Attack surface · Supply chain
- **Evidence**: `scripts/create-vm.sh:85` pins nothing:
  `SKILL_URL="https://raw.githubusercontent.com/OpenMinis/MinisSkills/main/free-tts/SKILL.md"`
  — a mutable `main`-branch URL, `curl | file` into the agent's skill
  directory with no SHA256 check (contrast `install-lima.sh:36-51` which
  does verify). The file is then executed as agent instructions.
- **Impact**: compromise of that repo/URL = arbitrary instructions injected
  into every new VM's coding agent.
- **Mapping**: **NIN-279** removes the free-tts instance; **GAP** — no issue
  covers integrity pinning for *future* skill downloads (recommend adding
  SHA256 pinning to `create-vm.sh` in NIN-279 or a new issue).

#### F-02 — Template state has drifted three ways
- **Severity: Medium** · Residual risk · Configuration management
- **Evidence**: `diff templates/hardened.yaml ~/.lima/_templates/hardened.yaml`
  → **substantially different files**: repo template (Chinese comments,
  installs node+python+git, opencode, edge-tts venv, free-tts) vs deployed
  template (English, installs only `nodejs npm ca-certificates`, no opencode
  provisioning). Third state: `wallstreet/lima.yaml` = deployed English
  template **plus** an extra writable mount `~/lima-shared/out`
  (`wallstreet/lima.yaml:26-28`). `create-vm.sh:60` copies repo → deployed on
  each run, so the deployed copy is stale only until the next `create-vm`.
- **Impact**: which controls a new VM actually gets depends on *how* it was
  created; audit conclusions and verification results diverge per VM.
- **Mapping**: **GAP** — no sibling issue owns template/deployed/instance
  consistency (recommend a small issue: "assert deployed template == repo
  template in verify-vm.sh").

#### F-03 — Lima install verification is strong but the pin is narrow
- **Severity: Low** · Residual risk · Supply chain
- **Evidence**: `scripts/install-lima.sh:36-51` — SHA256SUMS downloaded from
  the same origin as the asset (same-origin trust) **plus** an independent
  pinned hash, but only for `arm64 + 2.3.0`. Any other version/arch relies
  solely on the same-origin SHA256SUMS file.
- **Impact**: for non-pinned combos, a compromised release CDN could serve
  asset + matching sums together.
- **Mapping**: **GAP** (minor) — acceptable today (Mac-only, pinned combo in
  use); widen the pin table if other platforms are added.

### Area B — VM configuration

#### F-04 — Guest can reach the internal/LAN network
- **Severity: High** · Trust boundary violation (stated goal) · Network
- **Evidence (live)**: from `wallstreet`,
  `ping -c1 10.129.12.2` (a real LAN neighbour from the host ARP table)
  → **success**; `ip route get 10.129.12.2` → `via 192.168.5.2` (NAT).
  TCP to `10.129.12.2:443` failed (target-side filtering), but ICMP success
  proves the path exists. Outbound internet also allowed (`example.com` → 200).
- **Impact**: a compromised guest can initiate connections to every LAN
  host — directly contradicts the project goal "VM cannot access the
  internal/LAN network".
- **Mapping**: **NIN-271** (and its siblings NIN-270/272 for the Tailscale
  posture).

#### F-05 — hostLoopback:true opens three lateral paths (needed by proxy, conflicts with isolation goals)
- **Severity: High** · Trust boundary · Network · Cross-issue tension
- **Evidence (live)**:
  - guest → Mac loopback: canary listener on Mac `127.0.0.1:18923` reached
    from guest via `host.lima.internal` → `LOOPBACK-OK`;
  - guest → Mac **LAN IP** `10.129.13.222:18924` (listener on `0.0.0.0`) →
    `LAN-OK`;
  - guest → **other host-forwarded ports**: `host.lima.internal:57175`
    returned `SSH-2.0-OpenSSH_10.5p1` — i.e. any guest can reach any other
    guest's SSH/API through the host's loopback forwards;
  - `wallstreet/lima.yaml` `networkOpts.hostLoopback: true`, same in both
    templates.
- **Impact**: one compromised guest can attack Mac loopback services
  (dev servers, agent services, Clash) and every other VM's forwarded
  services. This is the single largest lateral-movement surface.
- **Tension**: NIN-273 *requires* host loopback for the Clash proxy
  (127.0.0.1:7890); NIN-264/267 want it gone. Any resolution must state
  which wins (e.g. per-VM opt-in, or proxy via a different channel).
- **Mapping**: **NIN-273** (proxy requirement), **NIN-264**, **NIN-267**
  (containment); doc part → F-17.

#### F-06 — Guest has no host-based firewall
- **Severity: Medium** · Attack surface · Host hardening
- **Evidence (live)**: `ufw status` → `Status: inactive`; no iptables rules
  observed. Currently harmless because inbound is blocked at the NAT (B1),
  but the moment Tailscale (NIN-266) or any inbound path is added, the guest
  has no second layer.
- **Impact**: defence-in-depth missing at the guest layer.
- **Mapping**: **NIN-264** (establish default-deny egress/ingress rules in
  guest before/with Tailscale).

#### F-07 — Writable Mac mount present on running VM (documented unlock, absent from repo template)
- **Severity: Low** · Trust boundary deviation
- **Evidence (live)**: guest `mount` shows
  `~/lima-shared/out … rw` alongside the `ro` main mount; created via
  cloud-init user-data (proven) following the unlock recipe in
  `guides/05` §unlock-1. Repo `templates/hardened.yaml:34-36` defines only
  the read-only mount.
- **Impact**: by design the VM can drop files onto the Mac at that path; if
  the VM is compromised, attacker-controlled files land in a Mac-visible
  directory (risk only if something on the Mac later executes/opens them).
  Also an instance of F-02 drift.
- **Mapping**: **NIN-265** (decide and document the writable-mount policy;
  keep the unlock as explicit opt-in).

#### F-08 — Passwordless root inside the guest
- **Severity: High** · Privilege · Residual risk
- **Evidence (live)**: `sudo -n -l` → `User lima may run ALL commands
  (ALL) NOPASSWD: ALL`; source `/etc/sudoers.d/90-cloud-init-users`
  (cloud-init default). Confirmed working (`sudo -n ufw status` succeeded).
- **Impact**: any code execution as `lima` = instant root; combined with
  F-13 (root-run npm installs) the whole guest is single-tier.
- **Mapping**: **NIN-268** (privileged work at build time only).

#### F-09 — OS auto-update present; CVE assurance missing
- **Severity: Low** · Residual risk · Patching
- **Evidence (live)**: `unattended-upgrades` package `ii`, service
  `enabled`+`active`, `20auto-upgrades` configured; template
  `upgradePackages: true`; guest `dpkg -l` shows current git
  (`1:2.55.0-1ubuntu1.1`) and `gh 2.105.0`.
- **Impact**: patches flow, but nothing verifies "no known vulnerabilities"
  — a regression could sit unnoticed.
- **Mapping**: **NIN-269** (remaining scope: periodic CVE check + report,
  not just blind upgrade).

#### F-10 — AppArmor loaded with 105 enforcing profiles; Seccomp off
- **Severity: Info** · Positive control with a note
- **Evidence (live)**: `aa-status` → 180 profiles, 105 enforce;
  `/proc/1/status Seccomp: 0` (normal for VMs — seccomp targets containers,
  and containerd is disabled in the template).
- **Mapping**: none (record only).

### Area C — App install and setup

#### F-11 — opencode service exposed to host *and* every guest, password-only auth
- **Severity: High** · Attack surface · Service exposure
- **Evidence (live)**: guest runs `opencode serve --service` (pid since
  Nov 27) listening `127.0.0.1:49374`; host forward `127.0.0.1:49374`
  (`lsof`); API probes without credentials:
  `/api`, `/api/session` → **401 `Authentication required`**; web UI routes
  → 200 (SPA shell only, no data). Auth material: plaintext
  `~/.config/opencode/service.json` → `{"password": …}` in the guest.
  Reachability from guest → `host.lima.internal:49374` → **200** (F-05 path).
- **Impact**: every guest and every host process can reach this service;
  only a locally-stored password stands between them and the agent's
  sessions/tools. No brute-force throttling observed at the reverse layer.
- **Mapping**: **NIN-275** (service mode + credentials + Tailscale-only
  access — must also close the host-forward path, not just set a password).

#### F-12 — Root-run, unpinned package installs during provisioning
- **Severity: Medium** · Supply chain · Privilege
- **Evidence**: repo template `templates/hardened.yaml:102`
  `sudo npm install -g @opencode/cli` (npm lifecycle scripts execute as
  root; version intentionally unpinned per comment), and `:108`
  `pip install edge-tts` unpinned. Deployed template omits both (F-02).
- **Impact**: a compromised npm/PyPI release executes as root in the guest
  at build time; unpinned = every build trusts "latest".
- **Mapping**: **NIN-268** (remove runtime/build sudo → install as user),
  **NIN-275** (latest-version policy — pin-with-override is the usual
  resolution), **NIN-279** (edge-tts/free-tts removal deletes half of this).

#### F-13 — free-tts defined in repo template; absent from running VM; verify-vm depends on it
- **Severity: Info** · Scope confirmation + cross-issue dependency
- **Evidence**: repo `templates/hardened.yaml:106-110` creates the
  `free-tts` venv + `edge-tts` symlink; `wallstreet` has **neither**
  (`~/.local/share/venvs` empty, no `edge-tts`, no free-tts skill — only a
  user-installed `wallstreet-explainer`). `scripts/verify-vm.sh:39` checks
  `edge-tts --version` and `:42-58` checks the free-tts skill.
- **Impact**: confirms NIN-279's premise; **dependency warning** — NIN-279
  must update `verify-vm.sh` or every post-removal VM fails verification.
- **Mapping**: **NIN-279** (include `verify-vm.sh` in its blast radius).

#### F-14 — Cron functional (root level proven)
- **Severity: Info** · Evidence for pending issue
- **Evidence (live)**: `cron` active; journal shows
  `CRON: (root) CMD (cd / && run-parts --report /etc/cron.hourly)` firing.
  No user-level (`lima`) cron job observed yet.
- **Mapping**: **NIN-278** — baseline works; remaining scope is
  user-context scheduling + an OpenCode-created job test.

#### F-15 — Toolchain/CLI inventory vs planned installs
- **Severity: Info** · Evidence for pending issues
- **Evidence (live, `wallstreet`)**: Python 3.14.8, node v24.19.0,
  npm 11.16.0, cargo present (**NIN-274 largely satisfied on this VM**);
  `gh` 2.105.0 installed but **not authenticated**; `ngh` present on host
  (`~/.local/bin/ngh`) but **not in guest**; `linear` CLI **not in guest**;
  Tailscale **not installed**.
- **Mapping**: **NIN-274** (verify per-VM, not just wallstreet),
  **NIN-276** (add `ngh` to guest), **NIN-277** (Linear CLI),
  **NIN-266** (Tailscale baseline absent).

### Area D — Cross-cutting

#### F-16 — Guides contradict the deployed security model
- **Severity: Medium** · Residual risk · Documentation
- **Evidence**: `guides/01-why-lima-and-security.md:83` presents the model
  as `hostLoopback: false` ("guest cannot reach Mac 127.0.0.1");
  `guides/02:137-139` shows a verification PASS "guest blocked from host
  127.0.0.1 services". Reality (F-05): `hostLoopback: true` and the guest
  **can** reach them. `verify-vm.sh:93-98` only *prints* the posture, never
  fails on it.
- **Impact**: reviewers/operators trusting the guides overestimate the
  isolation; the verify tool won't catch a posture regression.
- **Mapping**: **GAP** — no sibling issue owns documentation/verification
  consistency (fold into NIN-264 verification or a docs issue).

#### F-17 — Claimed host-firewall guest-to-host isolation not observable on this host
- **Severity: Low** · Evidence gap
- **Evidence**: NIN-263 context mentions prior "guest-to-host isolation via
  host firewall". On this macOS host: `/etc/pf.conf` is stock Apple
  (no custom anchors for Lima/guest), no Lima-related LaunchDaemons, and
  live guest→host loopback **succeeds** (F-05). (`pfctl -s rules` requires
  an admin password, so the *running* ruleset could not be dumped — the
  conclusion rests on file state + the successful connectivity probes.)
- **Impact**: either the isolation was never needed here (hostLoopback
  intentionally true for Clash), was deployed on a different (Linux) host,
  or was removed — currently indistinguishable; do not assume it exists.
- **Mapping**: **NIN-264** (re-establish explicitly if still wanted;
  macOS equivalent would be a pf anchor or `hostLoopback: false`).

#### F-18 — No guest monitoring, audit trail, or log retention policy
- **Severity: Low** · Residual risk · Detection
- **Evidence**: no IDS/log-forwarding config anywhere in the repo; guest
  `lima` user is in `systemd-journal` group (reads all journal entries —
  minor info disclosure, standard Lima default).
- **Impact**: compromise inside the guest leaves local-only traces that
  rotate away; nothing alerts the host.
- **Mapping**: **GAP** — no sibling issue covers detection/monitoring.

---

## Residual risk (after all sibling fixes land)

Even with NIN-264..279 fully implemented, the following remain and should be
accepted consciously or newly scoped:

1. **hostLoopback is a standing trade-off** (F-05): if NIN-273 keeps the
   Clash proxy on Mac loopback, paths 3–5 above stay open. Mitigation is
   per-VM opt-in + guest firewall (F-06/NIN-264), not full removal.
2. **Inter-VM reachability via host forwards** persists by design (guides/05
   documents VM↔VM as a feature); a compromised VM can still probe siblings.
   Accept or restrict with `portForwards: ignore` per VM.
3. **Password-only agent-service auth** (F-11) survives unless NIN-275 binds
   the service to Tailscale and drops the host loopback forward.
4. **Template/instance drift** (F-02) and **doc drift** (F-16) recur with
   every template edit unless a consistency check is added (GAP).
5. **Detection gap** (F-18): no in-guest or host-side monitoring of guest
   behaviour.
6. **Same-origin trust for non-pinned Lima combos** (F-03) and **unpinned
   npm/PyPI** (F-12) remain supply-chain exposure at build time.

## Mapping summary

| Finding | Severity | Mapped issue(s) |
|---|---|---|
| F-01 skill download no integrity | High | NIN-279 + **GAP** (pinning policy) |
| F-02 template three-way drift | Medium | **GAP** |
| F-03 Lima pin narrow | Low | **GAP** (minor) |
| F-04 guest reaches LAN | High | NIN-271 (w/ NIN-270, NIN-272) |
| F-05 hostLoopback lateral paths | High | NIN-273, NIN-264, NIN-267 |
| F-06 no guest firewall | Medium | NIN-264 |
| F-07 writable `out/` mount | Low | NIN-265 |
| F-08 passwordless sudo | High | NIN-268 |
| F-09 no CVE assurance | Low | NIN-269 |
| F-10 AppArmor on / Seccomp off | Info | — |
| F-11 opencode service exposure | High | NIN-275 |
| F-12 root-run unpinned installs | Medium | NIN-268, NIN-275, NIN-279 |
| F-13 free-tts + verify dependency | Info | NIN-279 (blast radius: verify-vm.sh) |
| F-14 cron baseline works | Info | NIN-278 |
| F-15 toolchain inventory | Info | NIN-274, NIN-276, NIN-277, NIN-266 |
| F-16 guides contradict reality | Medium | **GAP** |
| F-17 host-firewall claim unverified | Low | NIN-264 |
| F-18 no monitoring/detection | Low | **GAP** |

**Gaps not covered by any sibling issue** (call-outs per acceptance
criteria): skill-download integrity policy (F-01), template consistency
check (F-02), documentation/verification consistency (F-16), detection and
monitoring (F-18), plus the minor F-03 pin widening.

## Verification of this audit

- Every finding above cites `file:line` from `dev/enhancement` or a probe
  executed this session against `wallstreet`/this host (outputs summarized
  inline; session transcript is the raw evidence).
- Positive controls were proved, not assumed: read-only mount (write
  attempt failed), inbound isolation (no wildcard host listener), LAN path
  (real-neighbour ping), loopback path (canary listener), service auth
  (401 without credentials).
- No fix from sibling issues was implemented in this audit, per scope.
