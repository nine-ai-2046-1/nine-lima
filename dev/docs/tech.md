# nine-lima — Technical Overview

Last updated: 2026-12-02 (NIN-270: nftables enforces Tailscale inbound-only IPv4/IPv6 output while conntracked replies to inbound sessions remain allowed; real same-account peer proof is a documented human gate; NIN-266: Tailscale installed from its signed official apt repo, autostarted, daemon proxy converged, and create-vm auth keys handed off over stdin/file with redaction; real-key success is a documented human gate; NIN-278: cron installed + enabled as a template contract at build time, user-crontab (no-sudo) path proven, cron PAM/pam_env proxy-env nuance documented; NIN-276: gh + nine-gh clone + global `ngh` added to template/verify; NIN-274: build-time Rust toolchain + global TypeScript added to template/verify; NIN-279: free-tts/edge-tts install removed from template, create-vm and verify-vm; earlier: NIN-263 rework — audit refreshed to current branch + extended to NIN-273 machinery)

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
| `bin/lima-cli` | Unified CLI entry: `setup`, `create-vm`, `start-vm`, `verify-vm`, `check-drift`, `proxy` |
| `scripts/install-lima.sh` | Installs Lima to `~/.local` without Admin; pinned SHA256 verification |
| `scripts/create-vm.sh` | Installs template, creates/starts VM, converges proxy (ensure + guest converge + sync-env), optionally authenticates Tailscale from a redacted stdin/file/argument key handoff, runs verification (no skill downloads — NIN-279) |
| `scripts/start-vm.sh` | NIN-291: starts an EXISTING VM — wraps `limactl start` + marker → ensure → guest converge → sync-env; optional `--proxy PORT` (same contract as create-vm: 1-65535, 7891 reserved, no default, no auto-detect; invalid → error before any side effect); VM missing → clear error pointing at create-vm |
| `scripts/proxy.sh` | NIN-273 host helper: `marker` (from `--proxy` only) / `ensure` relay+tunnel / `sync-env` env carriers / `status` / `stop` |
| `scripts/proxy-relay.py` | SSRF fence between guest tunnel and Clash (public targets only) |
| `scripts/dev-proxy-fixture.py` | TEST-ONLY Clash stand-in for hosts without real Clash (proof/review reruns) |
| `scripts/verify-vm.sh` | Verification: toolchain (incl. cron, NIN-278), outbound net, read-only mounts, NIN-270 nftables direction policy, network posture, NIN-273 proxy narrow path + isolation canaries, **template drift (section 7 → `check-template-drift.sh`, NIN-280)** |
| `scripts/check-template-drift.sh` | NIN-280: **read-only** three-way drift detection — repo `templates/hardened.yaml` rendered with the marker port vs deployed `~/.lima/_templates/hardened.yaml` vs each instance `~/.lima/<name>/lima.yaml` (`limactl list`, field level). Exit 0 = clean, 1 = drift, 2 = usage error; never writes, never probes a port (D-005), no VM boot. Exposed as `lima-cli check-drift [name]` |
| `scripts/build-and-deploy.sh` | Deploys CLI/template/guides/skills to their usage locations |
| `templates/hardened.yaml` | The hardened Lima template (see below) |
| `agents/lima-cli/SKILL.md` | Master copy of the coding-agent skill |
| `guides/` | User guides (deployed to `~/lima-shared/nine-lima/guides/`) |

## Template security posture (`templates/hardened.yaml`)

Current settings as of this writing:

- `vmType: vz` — Apple Virtualization.framework (avoids QEMU CVEs).
- `networks: []` — no bridged/vmnet networks; NAT-only outbound.
- `hostLoopback: false` — guest CANNOT reach Mac loopback/LAN/gateway;
  the Clash proxy is reached instead through a **narrow ssh -R path**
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
- `mounts: ~/lima-shared` — single mount, **read-only**.
- SSH: random local port bound to 127.0.0.1, no agent forwarding, no X11,
  does not load host `~/.ssh` public keys.
- `containerd` disabled (user and system).
- `upgradePackages: false` — apt upgrade moved into the system provision
  stage, AFTER proxy converge (no direct-first window).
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
  **Tailscale (NIN-266)** uses the official suite-specific signed apt repo
  (not `install.sh | sh`): `tailscale` + `tailscale-archive-keyring` are
  installed, `tailscaled` is enabled/started and self-verified, and a
  marker-derived systemd drop-in gives the daemon the selected explicit
  proxy. Authentication is not an image artifact: the create-vm key is
  transferred over stdin to a root-only `/run` file, passed to Tailscale as
  `--auth-key=file:<path>`, then zeroed/deleted. Direct key argv remains an
  accepted compatibility form but is discouraged and never printed; the
  recommended form is `--tailscale-auth-key-stdin`. Generic verification
  reports, but does not require, a logged-in backend. **NIN-270** installs
  nftables and a dedicated `nine_lima_tailscale` OUTPUT table. It accepts
  conntrack `established,related` replies and rejects other output to IPv4
  `100.64.0.0/10` and IPv6 `fd7a:115c:a1e0::/48`, while explicitly preserving
  device-local Quad100 (`100.100.100.100` and `fd7a:115c:a1e0::53`). Thus a
  same-account peer may initiate an authorized inbound session but the VM
  cannot initiate one. An active/enabled oneshot service enforces the policy
  on every boot even while Tailscale is `NeedsLogin`; generic verification
  checks the effective rules read-only. This does not implement NIN-271 LAN
  blocking or NIN-272 public-exposure policy. Real-key authenticated peer
  success is a human-invoked verification gate.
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

- **F-04 (High)**: guest can reach LAN neighbours via NAT (NIN-271).
- **F-05 (High)**: `hostLoopback: true` opens guest→Mac-loopback,
  guest→Mac-LAN-IP, and guest→guest lateral paths — **resolved by
  NIN-273**: new template sets `hostLoopback: false` and reaches Clash via
  the narrow relay path (canary A proves gateway path 000, canary C proves
  LAN refused). Old-template VMs (e.g. `wallstreet`) keep the open paths
  until recreated (NIN-280).
- **F-08 (High)**: passwordless `sudo` for the guest user (NIN-268).
- **F-11 (High)**: `opencode serve` reachable from host and every guest,
  password-only auth (NIN-275).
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
- **F-06 (Medium)**: no guest firewall (NIN-264); **partially resolved by
  NIN-270 for Tailscale peer destinations only** (dedicated nftables inbound-
  only output policy), while LAN/public-exposure policy remains with
  NIN-271/NIN-272. **F-12 (Medium)**:
  root-run unpinned npm install (NIN-268/275; the `pip install edge-tts`
  half was removed by NIN-279).
- **F-09 (Low)**: patches flow but no CVE assurance (NIN-269;
  `upgradePackages` is now `false` — apt moved post-converge, D-004).
- **F-18 (Low)**: no monitoring/detection (**GAP**).
- **NIN-273 rework findings (2026-12-02)**: **F-19 (Medium)** one global
  proxy marker couples every VM's egress policy; **F-24 (Medium)**
  proxy-only egress is advisory — nothing enforces it in-guest
  (NIN-264); **F-20/F-21/F-23/F-25 (Low)** relay pid-kill identity,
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
