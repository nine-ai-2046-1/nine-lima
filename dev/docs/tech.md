# nine-lima — Technical Overview

Last updated: 2026-12-03 (NIN-269 adds build-time full APT convergence, security-only unattended upgrades, manual reboot/rebuild policy, and read-only point-in-time freshness verification; NIN-264 composes the access controls into behavioral verification: fail-closed `hostLoopback`, intended host SSH/proxy positives, synthetic public-ingress denial, and unauthenticated OpenCode rejection; NIN-265 filesystem isolation adds an explicit virtiofs allowlist, boot guard, service masks, and mount/forwarding/host-path verification; NIN-275 adds latest unpinned OpenCode, a managed systemd user service, secure create-time credentials, authenticated tailnet-only access and proxy inheritance; NIN-272 default-deny INPUT/FORWARD and no public Tailscale endpoints; authenticated external-peer proof remains a human gate; NIN-271 private/LAN blocking; NIN-270 Tailscale inbound-only output; NIN-266 signed Tailscale install/auth handoff; NIN-278 cron; NIN-276 gh/nine-gh; NIN-274 Rust/TypeScript; NIN-279 free-tts removal)

## Security audit

The full security and risk audit for this branch lives in
[audit-security-risk-2026-12-01.md](audit-security-risk-2026-12-01.md)
(26 findings — F-01..F-18 from the 2026-12-01 pass, F-19..F-26 added by
the 2026-12-02 rework covering the NIN-273 proxy machinery — severities,
evidence, issue mapping, residual risk, Appendices A/B with the exact
commands). Read it before changing network posture, provisioning, or the
template.

## What this project is

`nine-lima` provisions hardened Lima VMs on macOS for coding agents
(primarily OpenCode). One command creates a VM with a locked-down template,
installs the toolchain, and verifies the result.

## Components

| Path | Role |
|---|---|
| `install.sh` | One-line macOS installer (no Admin/sudo): clones/updates `~/.local/share/nine-lima-src` (with `gh repo clone` fallback for private repos) and runs `lima-cli setup` |
| `bin/lima-cli` | Unified CLI entry: `setup`, `create-vm`, `start-vm`, `tailscale`, `verify-vm`, `check-drift`, `proxy`, plus a thin `limactl` front door for `start` / `stop` / `shell` / `list` / `restart` / `delete` / `remove` / `rm` (NIN-393). `start` is not `start-vm`. Official `lima` is not replaced |
| `scripts/install-lima.sh` | Installs Lima to `~/.local` without Admin; pinned SHA256 verification |
| `scripts/create-vm.sh` | Installs template, creates/starts VM, converges proxy, optionally authenticates Tailscale (pre-finalize on new VM, or 256-bit token-gated boot handoff on existing finalized VM), optionally configures OpenCode credentials from secure stdin, and runs verification (no skill downloads — NIN-279) |
| `scripts/start-vm.sh` | NIN-291: starts an EXISTING VM — wraps `limactl start` + marker → ensure → guest converge → sync-env; optional `--proxy PORT` and `--tailscale-auth-key-stdin\|-file`; configured OpenCode services restart after env convergence |
| `scripts/tailscale-vm.sh` / `scripts/tailscale-handoff-lib.sh` | Host-controlled Tailscale workflow for finalized VMs (`lima-cli tailscale <login\|auth-key\|status>`): interactive AuthURL session and 256-bit token-gated one-shot auth-key handoff during root boot provisioning, with NO guest `--operator` or runtime `sudo` |
| `scripts/proxy.sh` | NIN-273 host helper: `marker` (from `--proxy` only) / `ensure` relay+tunnel / `sync-env` env carriers and configured OpenCode restart / `status` / `stop` |
| `scripts/proxy-relay.py` | SSRF fence between guest tunnel and Clash (public targets only) |
| `scripts/dev-proxy-fixture.py` | TEST-ONLY Clash stand-in for hosts without real Clash (proof/review reruns) |
| `scripts/verify-vm.sh` | Composite verification: toolchain, point-in-time NIN-269 APT/npm freshness (`--freshness-only` for just that check), intended `limactl` SSH and proxy paths, outbound net, exact NIN-265 read-only filesystem posture, NIN-270/NIN-271 direction and LAN rules, NIN-272/NIN-264 public-ingress behavior (transient wildcard listener + synthetic public-style interface), OpenCode unauthenticated/authenticated matrix and credential posture, and template drift |
| `scripts/check-template-drift.sh` | NIN-280: **read-only** three-way drift detection — repo `templates/hardened.yaml` rendered with the marker port vs deployed `~/.lima/_templates/hardened.yaml` vs each instance `~/.lima/<name>/lima.yaml` (`limactl list`, field level). Exit 0 = clean, 1 = drift, 2 = usage error; never writes, never probes a port (D-005), no VM boot. Exposed as `lima-cli check-drift [name]` |
| `scripts/build-and-deploy.sh` | Deploys CLI/template/guides/skills to their usage locations |
| `templates/hardened.yaml` | The hardened Lima template (see below) |
| `agents/lima-cli/SKILL.md` | Master copy of the coding-agent skill |
| `guides/` | User guides (deployed to `~/lima-shared/nine-lima/guides/`) |

## Template security posture (`templates/hardened.yaml`)

Current settings as of this writing:

- `vmType: vz` — Apple Virtualization.framework (avoids QEMU CVEs).
- `networks: []` — no bridged/vmnet networks; NAT-only outbound.
- `hostLoopback: false` — guest CANNOT reach Mac loopback/LAN/gateway. Generic
  verification now fails if this field is absent or drifted to true. NIN-264 also
  proves the composite boundary behavior with a transient `0.0.0.0` listener:
  guest loopback succeeds while a synthetic public-style non-loopback peer fails,
  with cleanup by trap. Host `limactl` SSH and the configured proxy path are
  checked as positive controls. Real authenticated Tailscale peer access remains
  a human gate because an unauthenticated VM cannot synthesize peer identity.
  The Clash proxy is reached instead through a **narrow ssh -R path**
  (NIN-273): guest `127.0.0.1:<port>` (loopback-only listener) → dedicated
  `ssh -R` → host filtering relay `127.0.0.1:7891` (SSRF fence: public
  targets only) → Clash `127.0.0.1:<port>`. `<port>` comes ONLY from
  `create-vm/start-vm --proxy <port>` (1-65535, no default, **no auto-detect** —
  Decision 2026-12-02); without the flag the marker is `absent` (direct).
  `propagateProxyEnv: false`,
  `portForwards: [{guestPort:<port>, ignore:true}]` (rendered per flag;
  block removed when absent). Host helper:
  `scripts/proxy.sh` (`marker|ensure|sync-env|status|stop`) +
  `scripts/proxy-relay.py`; guest converge tool:
  `/usr/local/sbin/nine-lima-proxy-converge` (marker-driven, anti-leak).
  The same marker converges a `tailscaled.service.d` drop-in because a
  system service does not inherit `/etc/environment`; the port changes only
  through explicit `--proxy` and the daemon restarts only when the drop-in
  changes. See guides/05 and design.md of `nin-273-clash-proxy-narrow-path`.
- `mountType: virtiofs` plus `mounts: ~/lima-shared` — the exact single host
  mount allowlist, **read-only**. NIN-265 installs a boot-time root-owned
  `nine-lima-filesystem-posture` guard that rejects extra/writable virtiofs,
  SMB/NFS/SSHFS/9p mounts, prohibited sharing/container commands, or enabled
  sharing services. The default image masks SMB, NFS, Docker, Podman, and
  containerd units. Generic verification separately checks Lima YAML, fstab,
  the runtime mount table, sensitive host paths, and write failure without
  writing the share. A guest with root can still alter guest state until
  NIN-268 removes runtime sudo/root; no root-resistance is claimed here.
- SSH: random local port bound to 127.0.0.1, no agent forwarding, no X11,
  and no loading of host `~/.ssh` public keys.
- `containerd` is disabled (user and system) and its service is masked.
- `upgradePackages: false` — NIN-269's apt convergence is owned by the system
  provision stage, AFTER proxy converge (no direct-first window). That stage
  performs `apt-get dist-upgrade`, rejects package holds and any residual
  candidate, installs `unattended-upgrades`, and enables daily security/ESM
  security updates. Ordinary release pockets are not enabled for unattended
  install. Automatic reboot is explicitly false; the verifier reports the
  reboot-required marker for operator scheduling. No verifier command upgrades
  a running VM.
- Provisioning (system): converge proxy config FIRST, then install nodejs,
  npm, python3, pip, venv, **rustc, cargo, rustfmt, clippy (NIN-274 —
  signed Ubuntu repos, no rustup, no new outbound host)**, git, **gh
  (NIN-276 — Ubuntu universe `2.46.0`, same signed repos, no new
  outbound host)**, curl, ca-certificates, unzip, **cron (NIN-278 —
  package from the same signed repos + `systemctl enable --now cron` +
  fail-loud self-verify `command -v crontab`/`is-active`/`is-enabled`,
  so installed+enabled is a template contract, not image luck; day-2
  job management is USER-LEVEL `crontab -e/-l/-r` with NO sudo —
  provisioning never touches a user crontab, and cron jobs inherit the
  marker-driven `/etc/environment` proxy block via cron's per-job PAM
  session (`pam_env`) — proven, see guides/03)** from official
  Ubuntu signed repos only; **single path** — proxy when marker=present
  (retry only, no direct fallback, loud failure), direct when absent.
  **Tailscale (NIN-266 / NIN-268 Option 1)** uses the official suite-specific
  signed apt repo (not `install.sh | sh`): `tailscale` +
  `tailscale-archive-keyring` are installed, `tailscaled` is enabled/started
  and self-verified, `tailscale set --operator="" --ssh=false --accept-routes=false`
  keeps daemon mutation root-locked on every boot, and a marker-derived systemd
  drop-in gives the daemon the selected explicit proxy. Inside finalized VMs,
  `tailscale up/down/set/funnel/serve/logout` are intentionally denied to the
  unprivileged runtime user (enforced and tested by `compromise-guest.sh`).
  Instead, Tailscale login/auth-key is host-controlled via `lima-cli tailscale`:
  - `lima-cli tailscale login [name] [--proxy PORT] [--no-wait]` reboots the
    finalized VM with a transient non-secret cidata param (`NINE_LIMA_TS_ACTION=login`,
    stripped from `lima.yaml` right after `limactl start`), starting a bounded
    10m root transient unit (`nine-lima-tailscale-login.service`) so `tailscaled`
    exposes a live `AuthURL` read unprivileged from the Mac host and resets
    Serve/Funnel upon login completion.
  - `lima-cli tailscale auth-key [name] (--stdin | --file PATH) [--proxy PORT]`
    (and `--tailscale-auth-key-*` on `start-vm` / `create-vm` for existing
    finalized VMs) generates a single-use 256-bit random token on the host,
    writes only `SHA256(token)` transiently to `lima.yaml` (removed right after
    `limactl start`), and streams `TOKEN\nKEY\n` over `limactl shell` to a
    root-owned 45s one-shot Unix socket `/run/nine-lima-ts-handoff.sock` during
    `mode: system`. Root verifies `hmac.compare_digest(sha256(token), expected)`
    (ignoring unauthenticated guest writes), immediately closes/unlinks the
    socket, writes the key briefly to a `0600` `/run` file for `tailscale up
    --auth-key=file:...`, zero-wipes/removes the file, and finishes finalization.
    Generic verification reports, but does not require, a logged-in backend. **NIN-270** installs
  nftables and a dedicated `nine_lima_tailscale` OUTPUT table. It accepts
  conntrack `established,related` replies and rejects other output to IPv4
  `100.64.0.0/10` and IPv6 `fd7a:115c:a1e0::/48`, while explicitly preserving
  device-local Quad100 (`100.100.100.100` and `fd7a:115c:a1e0::53`). Thus a
  same-account peer may initiate an authorized inbound session but the VM
  cannot initiate one. An active/enabled oneshot service enforces the policy
  on every boot even while Tailscale is `NeedsLogin`. **NIN-271 extends this
  same table** with `nin_lan_v4` (`10/8`, `172.16/12`, `192.168/16`, IPv4
  loopback/link-local, and `198.18/15`) and `nin_lan_v6` (`fc00::/7` and
  `fe80::/10`). NEW/untracked destinations in those sets are rejected only on
  non-loopback output, covering Tailscale-advertised LAN routes and direct NAT
  LAN access while guest loopback and conntracked replies remain usable. Only
  Lima gateway DNS (`192.168.5.2:{udp,tcp}/53`) and IPv6 neighbor-discovery/
  MLD control are exempted from the private block; public destinations remain
  outside it. Generic verification checks all effective rules read-only.
  **NIN-272 uses the same table** for `INPUT` and `FORWARD` default drop. It
  permits loopback and conntrack replies, SSH only from Lima's `192.168.5.2`
  gateway, required DHCP/IPv6 control packets, and same-account Tailscale peer
  CIDRs on `tailscale0`. A dedicated reconciler resets Tailscale Serve and
  Funnel whenever the daemon starts and immediately after keyed authentication,
  removing persisted public HTTPS endpoints without changing tailnet login
  state. Lima remains `networks: []`; implicit SSH is host-loopback-only, and
  the sole permitted explicit forwarding entry is NIN-273's `ignore: true`
  proxy port. Real-key same-account and external non-peer reachability remains
  a human-invoked verification gate.
  NIN-276 also clones `nine-gh` → `/opt/nine-gh` ONCE at build time
  (marker-derived proxy env, no auto-detect; `safe.directory` granted
  for that root-owned path so every account can git-operate on it) and
  installs the `ngh` gh-wrapper to `/usr/local/bin/ngh` (global —
  default PATH for all accounts, mode 0755, no runtime sudo; re-run =
  converging no-op). NIN-277 likewise clones `linear-cli` →
  `/opt/linear-cli` ONCE (same fail-loud contract), then installs it
  FROM SOURCE per its README: `npm ci` (lockfile sha512-pinned deps,
  only when `node_modules` is absent — re-run needs no network),
  `npm run build` (local tsc) and `ln -sfn` the built entry to
  `/usr/local/bin/linear` (symlink — relative ESM imports break if
  copied); self-verifies with the auth-independent `linear --version`
  (auth deliberately deferred — NIN-277 does not authenticate).
- Provisioning (user): installs `@opencode/cli` **and `typescript` (NIN-274
  — global `tsc` at build time)** globally via npm (no version
  pin), self-verifies (`opencode --version`, `tsc --version`); proxy env
  passed explicitly (`sudo env http_proxy=…`)
  when present. NIN-279: the `free-tts` venv + `edge-tts` symlink install
  was removed — new VMs do not get it.

## Known gaps (post-audit, NIN-263)

Confirmed by the [security audit](audit-security-risk-2026-12-01.md):

- **F-04 (High)**: guest LAN initiation was reachable via NAT — **addressed by NIN-271** in the NIN-270 nftables table for RFC1918, loopback/link-local, benchmark, ULA, and IPv6 link-local destinations; synthetic routed proof covers the kernel path and real authenticated Tailscale subnet-route proof is a named human gate.
- **F-05 (High)**: `hostLoopback: true` opens guest→Mac-loopback,
  guest→Mac-LAN-IP, and guest→guest lateral paths — **resolved by
  NIN-273**: new template sets `hostLoopback: false` and reaches Clash via
  the narrow relay path (canary A proves gateway path 000, canary C proves
  LAN refused). Old-template VMs (e.g. `wallstreet`) keep the open paths
  until recreated (NIN-280).
- **F-08 (High)**: passwordless `sudo` for the guest user (NIN-268).
- **F-11 (High)**: former `opencode serve` exposure to the host/guests —
  addressed by NIN-275: managed OpenCode service remains loopback-only, a
  separate user-authenticated gateway binds the requested guest port, and the
  NIN-272 input table permits only same-account `tailscale0` ingress plus
  explicit infrastructure exceptions; no host forwarding or public Tailscale
  endpoint exists. The real authenticated peer/public-negative proof remains a
  human gate.
- **F-01 (High)**: ~~`create-vm.sh` downloads the free-tts skill from a
  mutable third-party URL with no SHA256 pin~~ **resolved by NIN-279
  (2026-12-02)**: the download was removed together with the free-tts
  install — no skill/tool download remains in `create-vm.sh` or the
  template (the only downloader left, `install-lima.sh`, is
  SHA256-pinned); the integrity-pin policy for any future download is
  recorded where the download used to be.
- **F-02/F-16 (Medium)**: template/deployed/instance three-way drift →
  **NIN-280 detection implemented 2026-12-02** — `lima-cli check-drift`
  (`scripts/check-template-drift.sh`, read-only, exit 1 on drift) plus
  `verify-vm.sh` section 7, and the check normalizes the flag-rendered
  deployed form (expected = repo rendered with the marker port). Residual:
  `wallstreet` is still stale-template drift → recreate pending owner
  decision; guides vs reality on `hostLoopback: false` → **NIN-273 (landed)
  + NIN-264** (verify must fail on posture regression, not print it) —
  corrected per review 2026-12-01; NIN-279 keeps only free-tts/edge-tts
  removal + its `verify-vm.sh` blast radius + skill pinning.
- **F-06 (Medium)**: no comprehensive guest firewall (NIN-264); **partially
  resolved by NIN-270 for Tailscale peer destinations and NIN-271 for
  private/LAN destinations** in one dedicated output table. General input and
  public-exposure policy remains with NIN-272/related work. **F-12 (Medium)**:
  root-run unpinned npm install (NIN-268/275; the `pip install edge-tts`
  half was removed by NIN-279).
- **F-09 (Low)**: patches flow without residual verification — **addressed by
  NIN-269**: build-time full candidate convergence, security-only unattended
  APT, no automatic reboot/pin/downgrade, explicit rebuild policy for non-APT
  tools, and `verify-vm --freshness-only` checks index age, holds, APT/unattended
  simulations, reboot state and OpenCode npm `latest`. The result is explicitly
  point-in-time, not a claim of permanent zero CVEs; D-010 records the limits.
- **F-18 (Low)**: no monitoring/detection (**GAP**).
- **NIN-273 rework findings (2026-12-02)**: **F-19 (Medium)** one global
  proxy marker couples every VM's egress policy; **F-24 (Medium)**
  proxy-only **public** egress remains advisory because a broader guest
  default-deny is not implemented (NIN-264); NIN-271 independently blocks
  private/LAN destinations even if proxy variables are bypassed;
  **F-20/F-21/F-23/F-25 (Low)** relay pid-kill identity,
  upstream identity/port-squatting, relay connection limits, canary-B
  false alarm — all **open gaps with proposed dispositions in the audit**
  (no issues created); **F-22 (Low)** DNS rebinding accepted (D-004);
  **F-26 (Info)** test fixture in prod asset dir + fence unit tests not
  committed.
- ~~`free-tts` still defined in the repo template (NIN-279)~~ **resolved
  by NIN-279 (2026-12-02)**: template install, `create-vm.sh` skill
  download and `verify-vm.sh` checks all removed; proven on a fresh VM
  (`nin279-test`: no edge-tts / skill / venv, verification green).
- Tailscale installation/autostart/auth-key wiring is implemented by
  NIN-266; `linear` CLI **now ships in guest**
  (NIN-277: clone at `/opt/linear-cli`, global `/usr/local/bin/linear`,
  auth deferred — no credentials in the image); `ngh` landed with
  NIN-276 (`/usr/local/bin/ngh`, clone at `/opt/nine-gh`).

## Evidence / test VMs

Lima is installed on this host (`~/.local/bin/limactl`). VMs as of
2026-12-02: `for-verify` (Running — interactive, do not disturb),
`nin273-proof` (Running, NIN-273 narrow-path proof, expendable),
`default` (Running), `wallstreet` + `unit-coverage-assessment` (Stopped,
old-template evidence for F-05/F-07). `wallstreet`/`oc1`/`oc2` were built
from `hardened.yaml` (see audit Appendix A.1); `nin273-proof` is the
new-template (`hostLoopback: false`) evidence VM (audit Appendix B).
