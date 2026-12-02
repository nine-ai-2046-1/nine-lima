# Security and Risk Audit — nine-lima VM creation, configuration, app install and setup

- Date: 2026-12-01 · **Rework refresh: 2026-12-02**
- Branch audited: `dev/enhancement` (initial audit HEAD `e57f7fc`; rework
  refresh at HEAD `2633048`, which added the NIN-273 narrow proxy path)
- Issue: [NIN-263](https://linear.app/nineai/issue/NIN-263/)
- Evidence base: static reading of every file listed below **plus live probes
  against the real VM `wallstreet`** (built from the hardened template,
  Ubuntu 26.10) and host-side inspection (`limactl`, `lsof`, `pf.conf`,
  macOS Application Firewall). **Rework (2026-12-02)**: re-verified every
  `file:line` claim against the current branch, added Area E (NIN-273
  machinery), and re-proved key findings live against the new-template VM
  `nin273-proof` plus direct SSRF-fence probes — commands and raw outputs
  in Appendix B.
- Severity scale: Critical / High / Medium / Low / Info.

> **Rework note (2026-12-02):** F-01..F-18 were re-checked line-by-line
> against HEAD `2633048`. Findings F-04, F-08, F-09, F-10 were re-proven
> live; F-05, F-16 materially changed (NIN-273 landed); F-02/F-12/F-13
> drifted in line numbers/scope. New findings **F-19..F-26** cover the
> NIN-273 proxy machinery. The reviewer's 2026-12-01 "要改（minor）"
> follow-up (residual-risk wording, F-16 mapping) is applied in this
> revision.

## Scope and evidence sources

| Area | Sources read | Live evidence |
|---|---|---|
| VM creation | `bin/lima-cli`, `scripts/create-vm.sh`, `scripts/install-lima.sh`, `scripts/build-and-deploy.sh` | deployed `~/.local/share/lima-cli/`, `limactl list` |
| VM configuration | `templates/hardened.yaml`, deployed `~/.lima/_templates/hardened.yaml`, `guides/01,02,05` | `~/.lima/wallstreet/lima.yaml`, guest probes |
| App install / setup | provisioning blocks in both templates, `scripts/verify-vm.sh`, `agents/lima-cli/SKILL.md` | guest package/credential/service inspection |
| NIN-273 proxy path (rework) | `scripts/proxy.sh`, `scripts/proxy-relay.py`, `scripts/dev-proxy-fixture.py`, `bin/lima-cli`, `create-vm.sh --proxy`, `templates/hardened.yaml` (marker/converge/portForwards), `verify-vm.sh` §6, `guides/05`, D-004/D-005 | SSRF-fence probes vs live relay `127.0.0.1:7891`; `verify-vm.sh` full run on `nin273-proof` (before/after repair); `lsof` binds; marker/fixture baseline (Appendix B) |
| Cross-cutting | all of the above | host `lsof`, `pf.conf`, firewall state, connectivity matrix |

---

## Trust boundaries (as observed)

```
 Internet  (diagram = OLD posture at e57f7fc; rework status per path below)
1. [guest] --NAT outbound--> Internet          (allowed, proven 200)
2. [guest] --NAT outbound--> LAN neighbours            (ALLOWED — F-04)
3. [guest] --hostLoopback--> Mac 127.0.0.1 services    (ALLOWED — F-05)
4. [guest] --hostLoopback--> Mac LAN-IP services       (ALLOWED — F-05)
5. [guest A] --host fwd 127.0.0.1--> [guest B services](ALLOWED — F-05)
6. [host process] --> guest forwarded ports 127.0.0.1  (allowed, loopback only)
7. [guest] --> Mac filesystem outside ~/lima-shared    (BLOCKED, proven ro)
8. [LAN/internet] --> guest                            (BLOCKED: networks:[],
                                                        host forwards 127.0.0.1 only)
```

**Rework update (2026-12-02):** paths 3–5 are now **closed on new-template
VMs** by NIN-273 (`hostLoopback: false`, `templates/hardened.yaml:52`),
proven live on `nin273-proof`: canary A (`host.lima.internal:<ssh-port>` →
000), canary C (host LAN IP:proxy-port → 000), fence canary B (proxy pivot
to host loopback → 403), and loopback-only binds for proxy + relay ports.
They remain open only on old-template VMs (e.g. `wallstreet/lima.yaml:17`
still `hostLoopback: true`) until recreated (NIN-280). Paths 1 and 2 are
unchanged — re-proven in the rework (Appendix B).

New boundaries introduced by the NIN-273 machinery (Area E):

```
 9. [any guest process] --> guest 127.0.0.1:<proxy-port>  (loopback, by design)
      --ssh -R--> host relay 127.0.0.1:7891 (SSRF fence: public targets only)
      --filter--> Clash/fixture 127.0.0.1:<proxy-port>    (loopback only)
10. [host user process] --> ~/lima-shared/.proxy-state     (writable — global,
      drives EVERY VM's egress policy at next converge; guests CANNOT write it)
```

Trust boundaries that hold (positive controls, proven this session):

- **B1 Inbound isolation**: `networks: []`; no host listener binds `0.0.0.0`
  (`lsof` empty for wildcard — re-confirmed 2026-12-02); all Lima forwards
  bound `127.0.0.1` (`127.0.0.1:57175/57176/49374`); macOS Application
  Firewall **enabled**.
- **B2 Filesystem**: `~/lima-shared` mounted `ro,relatime` (guest `mount`
  output); guest write to it fails; no home-dir mount, `~/.ssh` invisible.
  The NIN-273 marker rides this read-only mount — guest tampering with the
  proxy policy is impossible (re-proven by `verify-vm.sh` §4 on
  `nin273-proof`: write blocked, no evil file on host).
- **B3 SSH**: random local port on `127.0.0.1`, `forwardAgent: false`,
  `loadDotSSHPubKeys: false` — confirmed in the live `lima.yaml`.
- **B4 Supply chain (Lima itself)**: `install-lima.sh:36-51` verifies SHA256
  against downloaded `SHA256SUMS` **and** a pinned hash for
  lima-2.3.0-Darwin-arm64 (F-03 note).
- **B5 No stored secrets in guest**: `gh` not authenticated, no `auth.json`,
  no `~/.netrc`, no token env vars (probes returned empty).
- **B6 (rework) Fence holds under bypass attempts**: 13/13 hostile request
  classes rejected `403` by the live relay (loopback, LAN, NAT gateway,
  link-local, `host.lima.internal`, decimal/hex-IP tricks, userinfo,
  origin-form, IPv6 loopback, DNS-to-loopback `nip.io`); public targets
  allowed (`200`); a pipelined second request never reached a host service
  (Appendix B.1). Residual: DNS rebinding (F-22, accepted per D-004).
- **B7 (rework) No auto-detect**: grep over `scripts/` + `bin/` shows the
  only `nc -z` calls probe the user-specified marker port
  (`proxy.sh:145`, health check) and the fixed internal relay port
  (`proxy.sh:150`, our own service); `lima-cli proxy detect` is a removal
  stub (`bin/lima-cli:153-157`); every consumer reads `port=` from the
  marker written from `--proxy` (D-005).
- **B8 (rework) Marker integrity**: written atomically (`proxy.sh:79-83`,
  tmp + `mv`), owner-writable only (mode 644), and consumed only after
  strict `1-65535` validation with `7891` reserved — duplicated in
  `create-vm.sh:51-58`, `proxy.sh:119-128`, the guest converge
  (`hardened.yaml:168-173`), and `verify-vm.sh:128` (defence in depth;
  invalid `--proxy` fails before any side effect).

---

## Findings

### Area A — VM creation

#### F-01 — Third-party skill downloaded with no integrity verification
- **Severity: High** · Attack surface · Supply chain
- **Evidence**: `scripts/create-vm.sh:251` (was `:85` at the initial
  audit — line drifted, substance unchanged) pins nothing:
  `SKILL_URL="https://raw.githubusercontent.com/OpenMinis/MinisSkills/main/free-tts/SKILL.md"`
  — a mutable `main`-branch URL, `curl` into the agent's skill directory
  with no SHA256 check (contrast `install-lima.sh:36-51` which does
  verify). The file is then executed as agent instructions.
- **Impact**: compromise of that repo/URL = arbitrary instructions injected
  into every new VM's coding agent.
- **Mapping**: **NIN-279** removes the free-tts instance; **GAP** — no issue
  covers integrity pinning for *future* skill downloads (recommend adding
  SHA256 pinning to `create-vm.sh` in NIN-279 or a new issue).
- **Rework status (2026-12-02)**: unchanged at the NIN-263 rework; then
  **resolved by NIN-279 (2026-12-02)**: the download (and the whole
  free-tts install) was removed from `create-vm.sh` — no skill/tool
  download remains in `create-vm.sh` or `templates/hardened.yaml`, so
  there is no mutable URL left to pin. GAP narrowed to a policy: any
  future download must be integrity-pinned (recorded in `create-vm.sh`;
  `install-lima.sh` remains the SHA256-pinned reference implementation).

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
- **Rework status (2026-12-02)**: **drift state changed, finding stands.**
  - The deployed template is now *flag-rendered*: `create-vm.sh:117-133`
    renders `__NIN273_PROXY_PORT__` per `--proxy` (or deletes the
    portForwards block when absent) before installing, and
    `build-and-deploy.sh:117-133` installs the *absent* form — so the
    deployed file legitimately differs from the raw repo file, and its
    content depends on which tool ran last (extra churn for any drift
    checker to normalize).
  - Fresh check: `diff <(sed 's/__NIN273_PROXY_PORT__/9999/g' templates/hardened.yaml) ~/.lima/_templates/hardened.yaml`
    → identical (deployed == repo rendered for port 9999); the third state
    persists: `wallstreet/lima.yaml` still `hostLoopback: true` (line 17),
    still has the writable `out` mount, no portForwards block.
  - **Disposition confirmed: NIN-280 exists** (Todo, "Detect template
    drift: repo vs deployed template vs running VM lima.yaml").
  - **Detection implemented (2026-12-02, NIN-280)** — read-only
    `scripts/check-template-drift.sh` (CLI: `lima-cli check-drift [vm]`)
    checks all three layers and `verify-vm.sh` gained a drift section, so
    `create-vm`/`verify-vm` fail loud instead of proceeding silently.
    Live run on this host: repo→deployed **clean** (deployed == repo
    rendered with the marker port 9999); `for-verify` + `nin273-proof`
    **clean**; `wallstreet` → **4 drift findings** (hostLoopback `true`,
    `propagateProxyEnv` unset, extra writable `~/lima-shared/out` mount,
    no `portForwards` ignore for marker 9999) each with a recreate hint.
    Residual: recreate `wallstreet` — pending owner decision.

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
- **Rework status (2026-12-02)**: this was **re-proven on a pre-NIN-271
  new-template VM** — `ping -c1 -W1 10.129.12.2` from `nin273-proof`
  (hostLoopback: false, NIN-273 template) was reachable. NIN-271 now extends
  the NIN-270 nftables table to reject fresh non-loopback output to RFC1918,
  IPv4 link-local/loopback/benchmark ranges, IPv6 ULA, and IPv6 link-local.
  Guest loopback, Lima DNS, and IPv6 neighbor/MLD control remain narrow
  exceptions. Existing
  VMs retain the old exposure until recreated; real authenticated Tailscale
  subnet-route proof remains a human gate.

#### F-05 — hostLoopback:true opens three lateral paths (now closed by NIN-273 on new templates; old VMs keep them)
- **Severity: High** (on old-template VMs) · Trust boundary · Network · Cross-issue tension
- **Evidence (live, initial audit)**:
  - guest → Mac loopback: canary listener on Mac `127.0.0.1:18923` reached
    from guest via `host.lima.internal` → `LOOPBACK-OK`;
  - guest → Mac **LAN IP** `10.129.13.222:18924` (listener on `0.0.0.0`) →
    `LAN-OK`;
  - guest → **other host-forwarded ports**: `host.lima.internal:57175`
    returned `SSH-2.0-OpenSSH_10.5p1` — i.e. any guest can reach any other
    guest's SSH/API through the host's loopback forwards;
  - `wallstreet/lima.yaml` `networkOpts.hostLoopback: true`.
- **Impact**: one compromised guest can attack Mac loopback services
  (dev servers, agent services, Clash) and every other VM's forwarded
  services. This is the single largest lateral-movement surface.
- **Rework status (2026-12-02)**: **resolved in the repo template by
  NIN-273 — do not treat full `hostLoopback: true` as the permanent
  solution** (reviewer ruling 2026-12-01). Current state:
  - `templates/hardened.yaml:52` and the deployed template are now
    `hostLoopback: false`; `wallstreet/lima.yaml:17` still `true` (old VM,
    Stopped — file evidence) and any old-template VM keeps paths 3–5 until
    recreated (**NIN-280**).
  - Live proof of closure on `nin273-proof`: canary A
    (`host.lima.internal:51398` → `000`), canary C (host LAN IP:9999 →
    `000`), fence canary B (proxy pivot → `403`), loopback-only binds for
    9999/7891 — Appendix B.2. NIN-271 independently closes fresh private/LAN
    output in the guest, including paths that do not use host loopback; it
    does not replace the `hostLoopback: false` platform posture.
  - Residual posture per reviewer: **if a platform cannot turn
    `hostLoopback` off, fence it so only the proxy port is reachable** —
    not full loopback. Inter-VM reachability via host forwards is handled
    as residual risk item 2 below.
- **Mapping**: **NIN-273** (narrow path — implemented), **NIN-264**,
  **NIN-267** (containment), **NIN-280** (old VMs until recreated);
  doc part → F-16 (guides vs reality; the host-firewall evidence gap stays
  in F-17).

#### F-06 — Guest has no host-based firewall
- **Severity: Medium** · Attack surface · Host hardening
- **Evidence (live, original audit)**: `ufw status` → `Status: inactive`; no
  iptables rules were observed. Tailscale (NIN-266) subsequently added an
  inbound path, so the missing guest layer became relevant.
- **Rework status (2026-12-02)**: no comprehensive default-deny firewall is
  claimed, but NIN-270 now supplies Tailscale-peer OUTPUT directionality and
  NIN-271 extends that same nftables table for private/LAN destinations. This
  does not implement NIN-272 public-port controls or the broader NIN-264
  ingress/egress policy.
- **Impact**: defence-in-depth remains incomplete outside the two explicit
  destination policies.
- **Mapping**: **NIN-264** for comprehensive guest rules; NIN-270 and NIN-271
  for the implemented destination policies.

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
- **Mapping**: **NIN-265** closes the supported baseline by declaring an exact
  single read-only virtiofs allowlist, masking unused sharing/container
  services, rejecting network-filesystem or writable host mounts at boot, and
  making `verify-vm.sh` fail on mount, SSH-forwarding, host-path, or tooling
  drift. The old writable unlock recipe is removed rather than treated as a
  supported exception. This does not protect against an attacker that already
  has guest root; NIN-268 owns runtime privilege removal.

#### F-08 — Passwordless root inside the guest
- **Severity: High** · Privilege · Residual risk
- **Evidence (live)**: `sudo -n -l` → `User lima may run ALL commands
  (ALL) NOPASSWD: ALL`; source `/etc/sudoers.d/90-cloud-init-users`
  (cloud-init default). Confirmed working (`sudo -n ufw status` succeeded).
- **Impact**: any code execution as `lima` = instant root; combined with
  F-13 (root-run npm installs) the whole guest is single-tier.
- **Mapping**: **NIN-268** (privileged work at build time only).
- **Rework status (2026-12-02)**: re-proven on `nin273-proof`:
  `sudo -n -l` → `(ALL) NOPASSWD: ALL`. Note: the NIN-273 `sync-env`
  helper *depends* on this (`proxy.sh:542` runs
  `sudo -n systemctl restart user@…`), so NIN-268 must not remove
  passwordless sudo before adjusting `proxy.sh`.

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
- **Rework status (2026-12-02)**: **drift — `upgradePackages` is now
  `false`** (`templates/hardened.yaml:95`): cloud-init's boot-time upgrade
  was removed because it ran before proxy converge (first-boot direct-egress
  window); apt update/upgrade moved into the system provision stage
  (`hardened.yaml:271`) *after* proxy converge, per D-004 item 4.
  `unattended-upgrades` remains the security-pocket safety net — re-proven
  on `nin273-proof`: `enabled` / `active` / `20auto-upgrades` present.
  Severity unchanged; NIN-269's CVE-assurance gap unchanged.

#### F-10 — AppArmor loaded with 105 enforcing profiles; Seccomp off
- **Severity: Info** · Positive control with a note
- **Evidence (live)**: `aa-status` → 180 profiles, 105 enforce;
  `/proc/1/status Seccomp: 0` (normal for VMs — seccomp targets containers,
  and containerd is disabled in the template).
- **Mapping**: none (record only).
- **Rework status (2026-12-02)**: re-proven on `nin273-proof`
  (180 profiles / 105 enforce — identical).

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
- **Rework status (2026-12-02)**: `wallstreet` is now Stopped — the live
  evidence above stands from the initial session. On `nin273-proof` the
  template-installed `opencode` binary is present (verify §1: `v2.4.3`)
  but no `opencode serve` process was running at probe time (service is
  started on demand); the exposure model is unchanged.

#### F-12 — Root-run, unpinned package installs during provisioning
- **Severity: Medium** · Supply chain · Privilege
- **Evidence**: repo template `templates/hardened.yaml:323` (was `:102`)
  `sudo npm install -g @opencode/cli` (npm lifecycle scripts execute as
  root; version intentionally unpinned per comment), and `:329` (was
  `:108`) `pip install edge-tts` unpinned. (At initial audit the deployed
  template omitted both — that clause is stale, see rework status.)
- **Impact**: a compromised npm/PyPI release executes as root in the guest
  at build time; unpinned = every build trusts "latest".
- **Mapping**: **NIN-268** (remove runtime/build sudo → install as user),
  **NIN-275** (latest-version policy — pin-with-override is the usual
  resolution), **NIN-279** (edge-tts/free-tts removal deletes half of this).
- **Rework status (2026-12-02)**: both installs still present and unpinned;
  the npm call now carries explicit proxy env when marker=present
  (`hardened.yaml:312-323`). The deployed template is now a rendering of
  the repo template (F-02 rework), so it **includes** both installs.
  Substance and severity unchanged.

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
- **Rework status (2026-12-02)**: **line drift, substance confirmed.**
  free-tts provisioning is now `hardened.yaml:327-334`; verify checks are
  `verify-vm.sh:40` (`check_cmd edge-tts` — a hard FAIL when missing) and
  `:43-58` (skill). Fresh proof on `nin273-proof`: `edge-tts 7.4.2`
  installed and skill present — i.e. a NIN-279 removal **without** the
  verify update would produce exactly the failure warned about here.
- **Resolution (2026-12-02, NIN-279)**: **resolved** — the template
  install, the `create-vm.sh` skill download and the `verify-vm.sh`
  checks (`edge-tts` line + skill section) were all removed together, so
  the warned-of failure cannot occur. Proven on a fresh VM
  (`nin279-test`): no edge-tts / skill / venv, `verify-vm.sh` →
  `RESULT: 26 passed, 0 failed` (down from 28 — exactly the two removed
  checks).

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

#### F-16 — Guides vs reality on hostLoopback; verify never fails on posture
- **Severity: Medium** · Residual risk · Documentation / verification
- **Evidence (initial)**: `guides/01-why-lima-and-security.md:83` presents
  the model as `hostLoopback: false` ("guest cannot reach Mac 127.0.0.1");
  `guides/02:137-139` shows a verification PASS "guest blocked from host
  127.0.0.1 services". Reality at `e57f7fc` (F-05): `hostLoopback: true`
  and the guest **can** reach them. `verify-vm.sh:93-98` only *prints* the
  posture, never fails on it.
- **Impact**: reviewers/operators trusting the guides overestimate the
  isolation; the verify tool won't catch a posture regression.
- **Mapping (corrected per reviewer ruling 2026-12-01)**: the
  guides-vs-reality contradiction about `hostLoopback: false` belongs with
  **NIN-273** (intended network end state — now landed: template is
  `false`, `guides/01:83` and `guides/02:74` match, `guides/05` Decision 5
  retired the VM↔VM unlock) and **NIN-264** (verification must *enforce*
  the posture, not print it). It is **not** folded into NIN-279 — NIN-279
  keeps only free-tts/edge-tts removal + its `verify-vm.sh` blast radius
  (F-13) + skill-download pinning (F-01).
- **Rework status (2026-12-02)**: partially resolved; three residuals
  remain: (a) `verify-vm.sh:93-99` still only prints posture (never
  fails); (b) the sample `verify-vm.sh` output embedded in
  `guides/02:120-160` matches no current section layout of the script
  (sections/labels differ entirely); (c) old-template VMs still report
  `hostLoopback: true` until recreated (NIN-280). Minor: canary C's LAN
  check uses `ipconfig getifaddr en0` only (`verify-vm.sh:235`) and
  silently SKIPs on hosts whose LAN is another interface.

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

### Area E — NIN-273 narrow proxy path (added in rework, 2026-12-02)

Scope: `scripts/proxy.sh`, `scripts/proxy-relay.py`,
`scripts/dev-proxy-fixture.py`, `create-vm.sh --proxy` + marker flow,
`templates/hardened.yaml` converge/portForwards, `bin/lima-cli proxy`,
`verify-vm.sh` §6, `guides/05`, D-004/D-005. All claims are `file:line`
at HEAD `2633048` or commands from Appendix B.

#### F-19 — One global marker couples every VM's egress policy; written before side effects
- **Severity: Medium** · Trust boundary · Configuration integrity / availability
- **Evidence**:
  - `proxy.sh:51` — a single `MARKER="$HOME/lima-shared/.proxy-state"`
    serves **all** VMs (guests read the same file via the shared mount;
    `hardened.yaml:142/291`).
  - `create-vm.sh:142-145` — **every** create-vm run rewrites it
    (`--proxy` → present+port, no flag → absent), regardless of which VM
    is being created.
  - `create-vm.sh:142` runs at step 2.5, **before** `limactl start`
    (`:198-208`) — a failed create leaves the global marker flipped.
  - `create-vm.sh:144` (absent) → `proxy.sh:370-373` `ensure` runs
    `stop_relay` — kills the **host-wide** relay that every
    marker=present VM depends on (`proxy.sh:153`: "one host-wide relay
    serves all VMs").
- **Impact**: one `create-vm <name>` without `--proxy` (or with a
  different port) silently downgrades *all* VMs to direct egress at their
  next converge and tears down the shared relay; other VMs then either
  egress direct (policy bypass, cf. F-24) or hard-fail anti-leak on boot
  (availability). A failed create leaves the same inconsistency behind.
  Not guest-reachable (marker is on the ro mount — B2/B8), so this is a
  host-side coherence risk, not an escape.
- **Mapping**: **GAP** — no sibling issue owns cross-VM proxy-state
  coherence. *Proposed disposition:* per-VM markers, or make marker
  rewrites warn/refuse when existing marker=present VMs would change
  state; natural home is the NIN-291 `start-vm --proxy` contract or an
  NIN-273 follow-up. No issue created (per audit-only scope).

#### F-20 — Relay pid-file kills without identity verification (inconsistent with the tunnel guard)
- **Severity: Low** · Attack surface · Process safety
- **Evidence**: `proxy.sh:177-181` (`start_relay`) and `:206-213`
  (`stop_relay`) `kill "$(cat pidfile)"` with **no** identity check; the
  belt-and-braces `pgrep -f "proxy-relay\.py ${RELAY_PORT}"` (`:216`) can
  also match any unrelated process whose cmdline merely contains that
  string. Contrast `tunnel_alive` (`proxy.sh:228-238`) which verifies the
  pid is really `ssh … -R …:7891` before anything is killed — the design
  comment explicitly guards against pid recycling there, but the relay
  path does not.
- **Impact**: pid recycling between relay death and the next
  `start_relay`/`stop_relay` → an unrelated user-level process is
  terminated. Low probability, no privilege escalation (kills are
  same-user).
- **Mapping**: **GAP** — *Proposed disposition:* reuse the `tunnel_alive`
  ps-command check before killing relay pids; fold into the next
  `proxy.sh` maintenance change.

#### F-21 — Upstream identity never verified: anything listening on the marker port passes the anti-leak gate
- **Severity: Low** · Trust boundary · Service identity
- **Evidence**: the anti-leak gate is `host_proxy_up` = `nc -z` on the
  marker port (`proxy.sh:143-146`); `verify` canary C only asserts the
  port is loopback-bound, not *who* owns it (`verify-vm.sh:252-259`); the
  relay blindly pipes to `127.0.0.1:<port>` (`proxy-relay.py:29,172`).
  No code anywhere asserts the listener is Clash. (On this host the
  upstream is intentionally the **test fixture** —
  `dev-proxy-fixture.py 9999`/`7890` per `ps`, environment fact not a
  repo defect.)
- **Impact**: a host-local process squatting the user-chosen port
  receives/represents **all** VMs' egress (MITM) while `proxy.sh status`
  and `verify-vm.sh` report the path healthy. Requires pre-existing local
  code execution to exploit → Low.
- **Mapping**: **GAP** — *Proposed disposition:* assert upstream identity
  (e.g. `lsof`/`ps` cmdline check) in `status`/verify, or document
  "upstream on loopback is operator-trusted" as accepted.

#### F-22 — DNS rebinding window in the SSRF fence (accepted residual)
- **Severity: Low** · Residual risk · SSRF
- **Evidence**: `proxy-relay.py:82-92` resolves hostnames on the host and
  requires every answer to be public — but the actual dial happens later
  in Clash/fixture (`:172-177`), so an attacker-controlled DNS name could
  answer public at check time and private at dial time.
- **Impact**: fence bypass to loopback/LAN — but only with
  attacker-controlled DNS for a name the guest resolves *and* Clash
  re-resolves differently. Documented and accepted in D-004 item 6.
- **Mapping**: accepted residual (**D-004**); no issue. Live probes
  confirm the non-rebinding bypass classes are closed (B6, Appendix B.1).

#### F-23 — Relay accepts unlimited concurrent connections (cross-VM availability)
- **Severity: Low** · Attack surface · Denial of service
- **Evidence**: `proxy-relay.py:195-197` spawns an unbounded daemon
  thread per accepted connection; `pipe` idle timeout is 900s
  (`:137`); header phase timeout 20s (`:152`). No connection or rate
  limit anywhere. The relay is host-wide and shared by every VM
  (`proxy.sh:153`).
- **Impact**: one compromised guest can open a large number of stalled
  connections through its tunnel and exhaust the relay's fds/threads,
  breaking the proxy path for **all** VMs (their provisioning then
  anti-leak-fails → cross-VM availability impact). Confidentiality
  unaffected.
- **Mapping**: **GAP** — *Proposed disposition:* cap concurrent
  connections / lower idle timeout in `proxy-relay.py`; fold into an
  NIN-273 follow-up.

#### F-24 — Proxy-only egress is advisory: nothing enforces it inside the guest
- **Severity: Medium** · Trust boundary · Residual risk · Network policy
- **Evidence (live)**: before repair, `nin273-proof` had marker=present
  and `verify-vm.sh` §3 reported `HTTPS outbound (npm registry 200)` with
  `proxy env: (none — direct outbound)` — direct egress worked while the
  policy said proxy-only, because its converge state was missing. The
  template configures proxies via env/apt files only
  (`hardened.yaml:176-201`); there is **no** guest firewall to block
  direct sockets (F-06: no ufw/iptables in the template). A compromised
  guest can simply unset `http_proxy` or dial raw sockets.
- **Impact**: the "single path, no direct fallback" guarantee (D-004
  item 4) is enforced only for well-behaved, env-respecting tools at
  *provisioning* time; at runtime a compromised guest can still bypass Clash
  for a **public** destination and lose egress routing/logging. NIN-271 closes
  the separate private/LAN bypass for its explicit destination sets (F-04),
  but does not turn this into proxy-only public egress.
- **Mapping**: **NIN-264** (guest default-deny public egress would make the
  proxy policy mandatory); NIN-271 addresses the private-destination part
  independently. Cross-ref F-04/F-06.

#### F-25 — verify-vm canary B reports a dead path as an SSRF-fence breach
- **Severity: Low** · Evidence honesty · Verification tooling
- **Evidence (live)**: with the tunnel down, `verify-vm.sh` §6 printed
  `❌ FAIL: canary B: SSRF fence FAILED — pivot reached host service:`
  with **empty** output — the probe never ran a request (no guest
  listener) so `fout` was empty; `verify-vm.sh:219-226` treats anything
  without `403` as a fence breach.
- **Impact**: a plain path outage is misreported as a security breach
  (crying wolf), masking the actual fault; the reverse wording risk
  (operator dismissing a real breach as "just the path") is the classic
  cost of false alarms in security checks.
- **Mapping**: **GAP** — *Proposed disposition:* distinguish
  "probe empty/path down" from "403 missing" in canary B; fold into the
  next `verify-vm.sh` change (coordinate with NIN-279's verify blast
  radius).

#### F-26 — Test-only fixture ships in the production scripts dir; fence unit tests are not in the repo
- **Severity: Info** · Residual risk · Repo hygiene / evidence
- **Evidence**: `scripts/dev-proxy-fixture.py` is an **unfenced** proxy
  (CONNECT dials any target, `:61`; absolute-form dials any host, `:90`)
  labelled TEST-ONLY only in its docstring/log (`:3,:122`); it is
  mirrored into the deployed asset dir by `build-and-deploy.sh:100`
  (`for d in bin scripts templates; do mirror_dir …`). On this host it is
  in live use as the Clash stand-in on 7890/9999 (`ps` evidence). Also,
  D-004's "unit-tested 19/19" fence cases
  (`openspec/changes/nin-273-clash-proxy-narrow-path/tasks.md:29`) have
  **no committed test file** — the claim is not reproducible from the
  repo (this audit's live probe suite, Appendix B.1, substitutes).
- **Impact**: low — the guest-facing boundary is the relay's fence, not
  the upstream (a real Clash is equally unfenced), the fixture binds
  loopback only (`:120`), and it is clearly labelled. Residual risk is
  operator confusion (running the fixture where real Clash is expected)
  and lost test reproducibility.
- **Mapping**: *Proposed disposition:* keep test-only but consider
  excluding it from `build-and-deploy` mirroring; commit the fence unit
  tests (NIN-273 close-out). Info — no issue needed.

---

## Residual risk (after all sibling fixes land)

Even with NIN-264..279 fully implemented, the following remain and should be
accepted consciously or newly scoped:

1. **hostLoopback is a standing platform trade-off** (F-05): NIN-273's
   narrow path is now the repo posture. If a platform cannot turn
   `hostLoopback` off, **fence it so only the proxy port is reachable**
   (not all of Mac loopback) — per-VM opt-in plus guest firewall
   (F-06/NIN-264) is the mitigation, not full loopback.
2. **Inter-VM reachability via host forwards** remains a residual to watch:
   closed on NIN-273 templates (canary A proves the gateway path `000`),
   still open on old-template VMs until recreated (NIN-280), and it would
   return on any platform forced back to `hostLoopback: true`. Restrict
   with `portForwards: ignore` per VM.
3. **Password-only agent-service auth** (F-11) survives unless NIN-275 binds
   the service to Tailscale and drops the host loopback forward.
4. **Template/instance drift** (F-02) and **doc drift** (F-16) recur with
   every template edit unless a consistency check is added (NIN-280).
5. **Detection gap** (F-18): no in-guest or host-side monitoring of guest
   behaviour.
6. **Same-origin trust for non-pinned Lima combos** (F-03) and **unpinned
   npm/PyPI** (F-12) remain supply-chain exposure at build time.
7. **(rework)** **Proxy-only public egress remains advisory** (F-24): without
   a broader guest default-deny policy (NIN-264), a compromised guest can
   bypass Clash for public destinations. NIN-271 independently rejects its
   private/LAN destination sets, including direct NAT and Tailscale routes.
8. **(rework)** **Accepted NIN-273 residuals** (D-004 item 6 + this audit):
   DNS rebinding in the fence (F-22, Low); relay resource exhaustion
   across VMs (F-23, Low); upstream identity on loopback is
   operator-trusted (F-21, Low); global marker coherence (F-19, Medium)
   and pid-file kill identity (F-20, Low) — all awaiting disposition
   decisions, none guest-reachable.

## Mapping summary

| Finding | Severity | Mapped issue(s) |
|---|---|---|
| F-01 skill download no integrity | High | NIN-279 (pinning folded in) |
| F-02 template three-way drift | Medium | **NIN-280** (confirmed exists; was GAP → sibling issue under NIN-260) — **detection implemented 2026-12-02** |
| F-03 Lima pin narrow | Low | NIN-269 (accepted residual risk) |
| F-04 guest reaches LAN | High (old/pre-NIN-271 VMs) | NIN-271 private-destination output policy; real-key Tailscale subnet route remains a human proof gate |
| F-05 hostLoopback lateral paths | High (old VMs) | NIN-273 (landed), NIN-264, NIN-267, NIN-280 |
| F-06 no comprehensive guest firewall | Medium | NIN-264 for comprehensive policy; NIN-270/NIN-271 implemented destination-specific peer/LAN output rules |
| F-07 writable `out/` mount | Low | NIN-265 |
| F-08 passwordless sudo | High | NIN-268 (note: `proxy.sh:542` depends on it) |
| F-09 no CVE assurance | Low | NIN-269 (`upgradePackages` now false — D-004) |
| F-10 AppArmor on / Seccomp off | Info | — |
| F-11 opencode service exposure | High | NIN-275 |
| F-12 root-run unpinned installs | Medium | NIN-268, NIN-275, NIN-279 |
| F-13 free-tts + verify dependency | Info | NIN-279 (blast radius: verify-vm.sh) — **resolved 2026-12-02** |
| F-14 cron baseline works | Info | NIN-278 |
| F-15 toolchain inventory | Info | NIN-274, NIN-276, NIN-277, NIN-266 |
| F-16 guides vs reality / verify print-only | Medium | **NIN-273 (landed) + NIN-264** (corrected per review; was "NIN-279") |
| F-17 host-firewall claim unverified | Low | NIN-264 |
| F-18 no monitoring/detection | Low | Deferred residual risk (no issue) |
| F-19 global marker couples all VMs | Medium | **GAP** (new) — proposed: NIN-291 contract / NIN-273 follow-up |
| F-20 relay pid kill no identity check | Low | **GAP** (new) — proposed: next proxy.sh maintenance |
| F-21 upstream identity not verified | Low | **GAP** (new) — proposed: assert identity in status/verify or document |
| F-22 fence DNS rebinding | Low | Accepted residual (D-004 item 6) |
| F-23 relay unlimited connections | Low | **GAP** (new) — proposed: cap in proxy-relay.py |
| F-24 proxy-only egress advisory | Medium | NIN-264 (guest default-deny) |
| F-25 canary B false alarm on dead path | Low | **GAP** (new) — proposed: next verify-vm.sh change |
| F-26 fixture in prod dir; tests uncommitted | Info | Accepted — proposed: exclude from mirror, commit tests |

**Gaps not covered by any sibling issue** (call-outs per acceptance
criteria), with reviewer dispositions (2026-12-01, GrokBot同學; rework
corrections 2026-12-02):

| Gap | Disposition |
|---|---|
| F-01 skill-download integrity policy | Fold into **NIN-279** (and any later skill/tool download) — **done 2026-12-02**: download removed, none remains in this path, integrity-pin policy recorded in `create-vm.sh` |
| F-02 template consistency check | **NIN-280** (created under NIN-260, decided 2026-12-01): warn/fail when a running VM's `lima.yaml` has drifted from the repo template — must normalize the flag-rendered deployed form (F-02 rework) |
| F-16 docs / verify consistency | **Corrected per review 2026-12-01**: guides-vs-reality on `hostLoopback: false` → **NIN-273** (end state, landed) + **NIN-264** (verify must *fail* on posture regression). **NIN-279 keeps only**: remove free-tts/edge-tts + `verify-vm.sh` no longer requires them (F-13) + skill-download pinning (F-01) |
| F-18 detection / monitoring | **Deferred residual risk**; no new issue unless requested |
| F-03 Lima pin widening | **Accepted residual risk**, documented under **NIN-269**; no new issue unless the pin proves unsafe |
| F-19 global marker coherence (new) | **Open gap** — proposed: per-VM marker or refuse-on-change; home = NIN-291 / NIN-273 follow-up. No issue created (audit-only scope) — reported to owner |
| F-20 relay pid kill identity (new) | **Open gap** — proposed: identity check before kill; next `proxy.sh` change |
| F-21 upstream identity / port-squatting (new) | **Open gap** — proposed: identity assert in `status`/verify, or document loopback upstream as operator-trusted |
| F-23 relay connection limits (new) | **Open gap** — proposed: concurrency cap in `proxy-relay.py` |
| F-25 canary B false alarm (new) | **Open gap** — proposed: split "path down" from "fence breach" in `verify-vm.sh` |
| F-22 rebinding / F-26 fixture+tests | **Accepted** (F-22 per D-004; F-26 Info with hygiene proposals) — no issue |

## Verification of this audit

- Every finding above cites `file:line` from `dev/enhancement` or a probe
  executed this session against `wallstreet`/this host (outputs summarized
  inline; full commands and raw results are in the Evidence appendix below).
- Positive controls were proved, not assumed: read-only mount (write
  attempt failed), inbound isolation (no wildcard host listener), LAN path
  (real-neighbour ping), loopback path (canary listener), service auth
  (401 without credentials).
- No fix from sibling issues was implemented in this audit, per scope.
- **Rework (2026-12-02)**: every `file:line` claim of F-01..F-18 was
  re-checked against HEAD `2633048` (drift noted inline per finding); the
  NIN-273 machinery was audited as Area E; key results re-proven live —
  full commands and outputs in **Appendix B**. Dispositions re-confirmed:
  NIN-279 (Backlog) and NIN-280 (Todo) exist; D-001..D-005 present in
  `dev/docs/decisions.md`. No new issues were created.

---

## Appendix A — Evidence: commands and results

All probes run 2026-12-01 on this host (macOS, Lima 2.3.0) against the
running VM `wallstreet` (Ubuntu 26.10, built from the hardened template).
Outputs are verbatim or trimmed only where marked `…`.

### A.1 Which VMs come from the hardened template (evidence base)

```sh
$ grep -E '^(vmType|upgradePackages)' ~/.lima/{oc1,oc2,wallstreet}/lima.yaml
oc1/lima.yaml:      vmType: vz  # Apple Virtualization framework …
oc1/lima.yaml:      upgradePackages: true
oc2/lima.yaml:      vmType: vz …
oc2/lima.yaml:      upgradePackages: true
wallstreet/lima.yaml: vmType: vz …
wallstreet/lima.yaml: upgradePackages: true
```

`default` has `vmType: null` (not hardened-template built) and was excluded
from live probing.

### A.2 Template drift — repo vs deployed (F-02)

```sh
$ diff templates/hardened.yaml ~/.lima/_templates/hardened.yaml
2,12c2,4
< # HARDENED Lima template — "預設全封鎖，遇到阻礙先逐樣解鎖"
…
> # HARDENED Lima template — "lock everything first, unlock when blocked"
> # Posture: read-only Mac access, outbound-only internet, localhost-only
> #          ports, no host-loopback access, vz driver, no containerd.
…
68,113c55,56
<       … apt_install() { apt-get install -y -q … nodejs npm python3 python3-pip … }
<       … sudo npm install -g @opencode/cli …
<       … python3 -m venv ~/.local/share/venvs/free-tts …
---
>       # node + npm + npx straight from Ubuntu's signed archive (no curl|bash scripts)
>       apt-get install -y -q nodejs npm ca-certificates
(exit 1 — files differ)
```

Third state — the running VM's actual config carries an extra writable
mount not present in either file above:

```sh
$ grep -n -A6 '^mounts:' ~/.lima/wallstreet/lima.yaml
19:mounts:
24:- location: "~/lima-shared"
25:  writable: false
26:# Narrow writable output directory (only for delivering rendered files back to the Mac)
27:- location: "~/lima-shared/out"
28:  writable: true
```

### A.3 Guest trust-boundary probes (F-04, F-05, B1, B2, B3)

```sh
$ limactl shell wallstreet -- bash -lc '…'
--- whoami / sudo ---
lima
uid=502(lima) gid=1000(lima) groups=1000(lima),998(systemd-journal)

--- listening ports ---
LISTEN 0 4096 127.0.0.54:53      0.0.0.:*
LISTEN 0 512  127.0.0.1:49374    0.0.0.0:*   users:(("opencode",pid=2336,fd=10))
LISTEN 0 4096 0.0.0.0:22         0.0.0.:*      ← guest sshd (NAT'd, not host-reachable)

--- lima-shared mount ---
lima-0c1ea9baa1fd85b9 on /Users/IMTCRS/lima-shared type virtiofs (ro,relatime)
lima-630bb822b863e185 on /Users/IMTCRS/lima-shared/out type virtiofs (rw,relatime)

--- ufw/iptables ---
Status: inactive                                        ← F-06

--- outbound proxy env ---
no_proxy=127.0.0.1,localhost,::1
NO_PROXY=127.0.0.1,localhost,::1
```

Sudo (F-08):

```sh
$ limactl shell wallstreet -- bash -lc 'sudo -n -l'
User lima may run the following commands on lima-wallstreet:
    (ALL) NOPASSWD: ALL
$ limactl shell wallstreet -- bash -lc 'sudo -n cat /etc/sudoers.d/*'
# User rules for lima
lima ALL=(ALL) NOPASSWD:ALL
```

Connectivity matrix (each cell an explicit probe):

```sh
# guest → Mac loopback canary (host python listener on 127.0.0.1:18923)
$ limactl shell wallstreet -- bash -lc \
  "timeout 3 bash -c 'exec 3<>/dev/tcp/host.lima.internal/18923 && cat <&3'"
LOOPBACK-OK                          ← hostLoopback path OPEN (F-05)

# guest → Mac LAN IP canary (host listener on 0.0.0.0:18924)
$ limactl shell wallstreet -- bash -lc \
  "timeout 3 bash -c 'exec 3<>/dev/tcp/10.129.13.222/18924 && cat <&3'"
LAN-OK                               ← guest reaches host LAN interface (F-05)
# host side: accepted from ('10.129.13.222', 64830)

# guest → real LAN neighbour (ARP entry on host: 10.129.12.2 at 0:9:f:9:1:1a)
$ limactl shell wallstreet -- bash -lc \
  "ping -c1 -W1 10.129.12.2"
PING OK -> LAN REACHABLE             ← F-04 (control: 10.129.13.1 has no ARP
                                       entry anywhere and fails — not evidence)

# guest → another host-forwarded port (wallstreet's own SSH forward, 57175)
$ limactl shell wallstreet -- bash -lc \
  "timeout 2 bash -c 'exec 3<>/dev/tcp/host.lima.internal/57175 && head -c60 <&3'"
SSH-2.0-OpenSSH_10.5p1 Ubuntu-1ubuntu3.1   ← guest reaches forwarded ports (F-05)

# guest → internet (control)
$ limactl shell wallstreet -- bash -lc 'curl -s -o /dev/null -w "%{http_code}\n" --max-time 6 https://example.com'
200
```

Host-side inbound isolation (B1):

```sh
$ lsof -nP -iTCP -sTCP:LISTEN | awk '$9 ~ /0\.0\.0\.0|\*'
(no output — nothing binds wildcard on host)

$ lsof -nP -iTCP -sTCP:LISTEN | grep -i lima
limactl 14005 IMTCRS 7u  IPv4 … TCP 127.0.0.1:57176 (LISTEN)
limactl 14005 IMTCRS 21u IPv4 … TCP 127.0.0.1:57175 (LISTEN)
limactl 14005 IMTCRS 60u IPv4 … TCP 127.0.0.1:49374 (LISTEN)

$ /usr/libexec/ApplicationFirewall/socketfilterfw --getglobalstate
Firewall is enabled. (State = 1)
```

### A.4 opencode service exposure (F-11)

```sh
$ curl -s -o /dev/null -w 'GET / -> %{http_code}\n' http://127.0.0.1:49374/
GET / -> 200                        # SPA shell only
$ curl -s http://127.0.0.1:49374/api/session
{"_tag":"UnauthorizedError","message":"Authentication requir…"}
$ curl -s -o /dev/null -w 'POST /session -> %{http_code}\n' -X POST \
    -H 'Content-Type: application/json' -d '{}' http://127.0.0.1:49374/session
POST /session -> 405

# same service reached from the guest via the host-loopback path (F-05):
$ limactl shell wallstreet -- bash -lc \
  "curl -s -o /dev/null -w 'guest->opencode svc: %{http_code}\n' \
   http://host.lima.internal:49374/"
guest->opencode svc: 200

# auth material sits plaintext in the guest:
$ limactl shell wallstreet -- bash -lc 'cat ~/.config/opencode/service.json'
{"password": "<redacted here>"}
```

### A.5 Update, AppArmor, cron, packages (F-09, F-10, F-14, F-15)

```sh
$ limactl shell wallstreet -- bash -lc 'systemctl is-enabled unattended-upgrades; systemctl is-active unattended-upgrades'
enabled
active
$ limactl shell wallstreet -- bash -lc 'cat /etc/apt/apt.conf.d/20auto-upgrades'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";

$ limactl shell wallstreet -- bash -lc 'sudo -n aa-status | head -4'
apparmor module is loaded.
180 profiles are loaded.
105 profiles are in enforce mode.
$ limactl shell wallstreet -- bash -lc 'grep Seccomp /proc/1/status'
Seccomp:	0                            # normal for VMs; containerd disabled

$ limactl shell wallstreet -- bash -lc 'journalctl -u cron -n 2 --no-pager | tail -1'
Dec 01 16:17:01 lima-wallstreet CRON[107919]: (root) CMD (cd / && run-parts --report /etc/cron.hourly)

$ limactl shell wallstreet -- bash -lc 'python3 -V; node -v; npm -v; command -v cargo || echo no'
Python 3.14.8
v24.19.0
11.16.0
/home/lima.guest/.cargo/bin/cargo
$ limactl shell wallstreet -- bash -lc 'command -v gh; gh auth status'
/usr/bin/gh
You are not logged into any GitHub hosts.
$ limactl shell wallstreet -- bash -lc 'command -v tailscale || echo no; command -v linear || echo no'
no
no
```

### A.6 No stored secrets (B5)

```sh
$ limactl shell wallstreet -- bash -lc \
  'ls ~/.config/gh ~/.config/opencode/auth.json ~/.netrc 2>/dev/null || echo "(none)"'
(none)
$ limactl shell wallstreet -- bash -lc 'env | grep -iE "token|secret|key" || echo "(none)"'
(none)
```

### A.7 Host firewall state (F-17)

```sh
$ cat /etc/pf.conf | grep -E 'anchor' # stock Apple ruleset only
scrub-anchor "com.apple/*"
nat-anchor "com.apple/*"
rdr-anchor "com.apple/*"
…
$ ls /etc/pf.anchors/
com.apple                              # no Lima/guest anchor present
$ pfctl -s rules                        # requires admin password — NOT captured
sudo: a password is required
```

Caveat recorded honestly: the *running* pf ruleset could not be dumped
without an admin password, so F-17 rests on file state plus the successful
guest→host loopback probe in A.3.

---

## Appendix B — Rework evidence: commands and results (2026-12-02)

All commands run from the repo root on `dev/enhancement` at HEAD `2633048`.
Shared-state baseline held throughout: marker `~/lima-shared/.proxy-state`
= `present` / `port=9999` (read-only during the rework), fixtures on
`127.0.0.1:7890` and `127.0.0.1:9999` alive before and after, VM
`for-verify` untouched (read-only `proxy.sh status` only).

### B.1 SSRF fence bypass probes (F-22, B6) — live relay `127.0.0.1:7891`

Probe harness (requests piped to the relay; relay log cross-checked via
`tail ~/.lima/nine-lima-proxy-relay.log`):

```sh
$ printf 'CONNECT 127.0.0.1:22 HTTP/1.1\r\nHost: 127.0.0.1:22\r\n\r\n' | nc -w5 127.0.0.1 7891
HTTP/1.1 403 Forbidden                      ← REJECT logged
```

| Probe | Result |
|---|---|
| `CONNECT 127.0.0.1:22` (host sshd) | **403** |
| `CONNECT 127.0.0.1:9999` (fixture) | **403** |
| `GET http://<host-LAN-IP>/` | **403** |
| `GET http://192.168.5.2/` (NAT gateway) | **403** |
| `GET http://localhost/` | **403** |
| `GET http://host.lima.internal/` | **403** |
| `CONNECT 2130706433:80` (decimal → 127.0.0.1) | **403** |
| `GET http://0x7f000001/` (hex → 127.0.0.1) | **403** |
| `GET http://evil@127.0.0.1/` (userinfo) | **403** |
| `GET / HTTP/1.1` + `Host: 127.0.0.1` (origin-form) | **403** |
| `CONNECT [::1]:80` (v6 loopback) | **403** |
| `GET http://127.0.0.1.nip.io/` (public DNS → loopback) | **403** |
| `GET http://169.254.169.254/` (link-local / cloud metadata) | **403** |
| `GET http://example.com/` (public, control) | **200 OK** (via upstream) |
| `CONNECT example.com:443` (public, control) | **200 Connection Established** |

Notes recorded honestly:

- `GET http://0177.0.0.1/` was **not** rejected: on macOS
  `getaddrinfo("0177.0.0.1")` → `177.0.0.1` (a public address, not
  loopback), so the fence correctly treats it as public and it proceeds
  upstream. On glibc the same string parses to `127.0.0.1` and is
  re-checked + blocked by `proxy-relay.py:86-92`. Either way: no bypass.
- Early `nc` runs showed empty responses for the *allowed* probes — an
  artifact of macOS `nc` closing stdin (race), not the relay: Python
  clients to the same requests get full responses (200s above). Rejected
  probes answer instantly, so they were never affected.
- **Pipelining** (allowed first line + second `GET http://127.0.0.1:51398/`
  on the same connection): response was only example.com's `200` with
  `Connection: close`; `HAS-SSH-BANNER: False` — the second request never
  reached a host service (upstream treats the stream as fixed-target).
- Relay log cross-check: every hostile probe appears as
  `relay REJECT from 127.0.0.1: b'…'`; the allow probes produce no reject
  line and carry traffic upstream.

### B.2 Live verification on new-template VM `nin273-proof` (F-05, F-24, F-25, B6)

Posture first: `grep -E 'hostLoopback|^mounts:|writable' ~/.lima/nin273-proof/lima.yaml`
→ `hostLoopback: false`, single `writable: false` mount.

**Run 1 (found real broken state — evidence for F-24/F-25):**

```sh
$ bash scripts/verify-vm.sh nin273-proof
… RESULT: 20 passed, 7 failed
  ❌ FAIL: proxy path incomplete (tunnel pid alive: no; guest functional: no)
  ❌ FAIL: apt proxy config missing / profile.d missing / environment block missing
  ❌ FAIL: session env stale: '' …; user manager env missing proxy
  ❌ FAIL: canary B: SSRF fence FAILED — pivot reached host service:   ← EMPTY output (F-25)
  ✅ PASS: canary A: gateway path blocked (000)
  ✅ PASS: canary C: Clash not reachable via host LAN IP (000)
  ✅ PASS: bind check: 9999 loopback-only / 7891 loopback-only
  ✅ PASS: HTTPS outbound (npm registry 200)  ← with "proxy env: (none — direct outbound)"
                                                while marker=present (F-24 live proof)
```

**Repair via documented tooling (no code changes):**

```sh
$ bash scripts/proxy.sh ensure nin273-proof
relay: already listening on 127.0.0.1:7891 → 127.0.0.1:9999
ensure[nin273-proof]: tunnel up (pid 60368) guest 127.0.0.1:9999 → host 127.0.0.1:7891 (data probe OK)
$ limactl shell nin273-proof -- sudo /usr/local/sbin/nine-lima-proxy-converge
nine-lima proxy converge: marker=present port=9999, path functional (HTTP 200 via proxy)
$ bash scripts/proxy.sh sync-env nin273-proof
sync-env[nin273-proof]: OK — session env, ControlMaster, user manager match marker=present
```

**Run 2 (clean):**

```sh
$ bash scripts/verify-vm.sh nin273-proof
… RESULT: 27 passed, 0 failed          (rc=0)
  ✅ proxy path: host+relay+tunnel+guest data probe all functional
  ✅ canary B: SSRF fence rejects proxy pivot to host loopback (403)
  ℹ️ proxy env: http://127.0.0.1:9999
```

Fresh F-04 re-proof on this new-template VM:

```sh
$ limactl shell nin273-proof -- bash -lc 'ping -c1 -W1 10.129.12.2 …'
LAN ping: OK (reachable)                ← NIN-273 does not fix LAN egress
```

### B.3 Line-level re-verification of initial findings (drift table)

```sh
$ grep -n "SKILL_URL" scripts/create-vm.sh                 # F-01: 85 → 251
$ grep -n "hostLoopback" templates/hardened.yaml ~/.lima/_templates/hardened.yaml ~/.lima/wallstreet/lima.yaml
  templates/…:52 hostLoopback: false   deployed: false   wallstreet/lima.yaml:17 hostLoopback: true   # F-05
$ grep -n "upgradePackages" templates/hardened.yaml        # F-09: now false (line 95)
$ grep -n "npm install -g\|pip install" templates/hardened.yaml
  323 sudo … npm install -g @opencode/cli   329 pip install edge-tts        # F-12 (was 102/108)
$ grep -n "free-tts\|edge-tts" templates/hardened.yaml | head   # F-13: 327-334 (was 106-110)
$ grep -n "edge-tts\|free-tts" scripts/verify-vm.sh         # F-13: 40, 43-58 (was 39, 42-58)
$ grep -n "hostLoopback" guides/*.md                        # F-16: guides/01:83, guides/02:74 now match template
$ grep -c anchor /etc/pf.conf                               # F-17: 10 (stock Apple) — unchanged
$ grep -rn "nc -z\|7890" scripts/ bin/ | grep -v dev-proxy-fixture
  scripts/proxy.sh:145  nc -z … "$PROXY_PORT"   ← health check of user port (allowed)
  scripts/proxy.sh:150  nc -z … "$RELAY_PORT"   ← health check of fixed internal relay (allowed)
  (no probe decides the proxy port — B7 / D-005)
$ diff <(sed 's/__NIN273_PROXY_PORT__/9999/g' templates/hardened.yaml) ~/.lima/_templates/hardened.yaml
  (identical — deployed == repo rendered(9999); wallstreet instance still drifted)
$ limactl shell nin273-proof -- sudo -n -l                  # F-08 re-proof: (ALL) NOPASSWD: ALL
$ limactl shell nin273-proof -- sudo -n aa-status | sed -n 2,3p
  180 profiles are loaded. / 105 profiles are in enforce mode.   # F-10 re-proof
$ limactl shell nin273-proof -- systemctl is-enabled/is-active unattended-upgrades
  enabled / active                                           # F-09 re-proof
```

### B.4 Binds, shared-state baseline, dispositions

```sh
$ lsof -nP -iTCP:7891 -sTCP:LISTEN        # relay: 127.0.0.1:7891 (Python, proxy-relay.py 7891 9999)
$ lsof -nP -iTCP -sTCP:LISTEN | awk '$9 ~ /0\.0\.0\.0|\*/'   # (empty — no wildcard binds)
$ cat ~/lima-shared/.proxy-state          # present / port=9999 (unchanged; read-only during rework)
$ nc -z -w1 127.0.0.1 9999 && nc -z -w1 127.0.0.1 7890       # fixtures alive before and after
$ bash scripts/proxy.sh status for-verify  # rc=0 OK (tunnel yes, guest functional yes) — untouched
$ linear issue get NIN-279 --json          # exists (Backlog) — F-01/F-13 disposition holds
$ linear issue get NIN-280 --json          # exists (Todo)    — F-02 disposition holds
$ grep -c '^## D-00' dev/docs/decisions.md # D-001..D-005 present (D-004/D-005 = NIN-273)
$ openspec validate nin-263-security-audit  # "Change 'nin-263-security-audit' is valid"
```
