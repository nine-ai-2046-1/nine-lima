# Tasks: nin-273-clash-proxy-narrow-path

> **Rework (Decision 2026-12-02, mid-review):** no auto-detect, port only
> from `--proxy`. See §8 — §1/§2/§3 items below were rewritten accordingly
> (original `detect` behaviour removed).

## 1. Host helper (`scripts/proxy.sh` + `proxy-relay.py`)

- [x] 1.1 `marker <present|absent> [port]`: flag-driven marker writer
  (replaces the removed `detect` probe — **no `nc`/probe of any port**,
  Decision 2026-12-02). `present` requires a valid 1–65535 port (7891
  reserved for the relay → hard error); marker stores `port=<N>` +
  timestamp. Missing marker in `ensure`/`sync-env` → hard error telling
  the user to run create-vm/start-vm — never a probe.
- [x] 1.2 `ensure [--wait] <vm>`: anti-leak gate first (probes ONLY the
  marker's user-specified port — never scans), filtering relay
  (7891, upstream = marker port) up before the tunnel, dedicated
  `ssh -R 127.0.0.1:<port>:127.0.0.1:7891` (ControlPath=none,
  ExitOnForwardFailure, keepalives), per-VM pid file, data-probe
  confirmation; `absent` → tear down tunnel+relay. `--wait` adds bounded
  ssh wait + **supervisor loop** (auto
  re-establish on loss until terminated) — required because Lima's
  first-boot `terminate-user` kills the session (found in proof run #1).
- [x] 1.3 `status <vm>`: report (present → four-level: host Clash /
  relay / tunnel pid / guest data probe, port from marker).
- [x] 1.4 `stop <vm>` + unit smoke tests: Path A/B, anti-leak ordering
  (Clash down → error BEFORE relay starts), stale-pid/orphan healing,
  supervisor start/TERM (tunnel survives supervisor death).
- [x] 1.5 `proxy-relay.py` SSRF fence: unit-tested 19/19 request cases;
  live-proven (4 rejections logged, zero pivots reached the fixture).

## 2. Template (`templates/hardened.yaml`)

- [x] 2.1 `networkOpts.hostLoopback: false`, `propagateProxyEnv: false`,
  `portForwards: [{guestPort: __NIN273_PROXY_PORT__, ignore: true}]`
  rendered per `--proxy` (absent → block removed, Decision 2026-12-02),
  `upgradePackages: false` (cloud-init apt would precede our converge).
- [x] 2.2 Close Lima's own first-boot apt: `mode: dependency` with
  `skipDefaultDependencyResolution: true` (30-install-packages would apt
  before our converge). Zero loss for this template (verified: sshfs/uidmap/
  iptables not needed, rsync preinstalled).
- [x] 2.3 Converge tool as `mode: data` →
  `/usr/local/sbin/nine-lima-proxy-converge`: marker-driven write/remove of
  apt conf + profile.d + `/etc/environment` block, bounded functional wait
  when present, hard-fail anti-leak on missing marker/broken path. Marker
  path derived from `/etc/fstab` (`{{.Home}}` = guest home — bug found in
  proof run #1).
- [x] 2.4 `mode: system` runs converge FIRST, then apt on the single
  configured path (retry only, no direct fallback), then upgrade.
  `mode: user` npm/pip with marker-based env (`sudo env …` when present).
- [x] 2.5 `limactl template validate` + `bash -n` on all four scripts.

## 3. Wiring (`scripts/create-vm.sh`, `bin/lima-cli`)

- [x] 3.1 create-vm order: parse+validate `--proxy` (1–65535, no default)
  → render template (`__NIN273_PROXY_PORT__` / block removal) →
  `marker present <port>|absent` (+ patch existing instance `lima.yaml`
  portForwards) → background `ensure --wait`
  (supervisor) → `limactl start` → supervisor lifecycle (TERM-if-alive /
  collect-exit-status-if-dead) → foreground `ensure` → guest converge
  re-run (running-VM marker changes; old-template VMs skip with note).
- [x] 3.2 Skill download: no unset-proxy fallback (retry only; inherits
  `/etc/environment` proxy; loud failure).
- [x] 3.3 `lima-cli proxy status|ensure|stop|sync-env` subcommand + usage
  (`proxy detect` removed with a pointing error message; `--proxy` documented
  in create-vm flags).
- [x] 3.4 Fix `--memory/--disk` human-size conversion (limactl takes GiB
  floats — usage promised "4GiB" but it errored; `to_gib` + unit tests).
  Note: the bytes-conversion fix on the other branch does not match this
  limactl's semantics.
- [x] 3.5 `proxy.sh sync-env <vm>` (design delta from proof run #2):
  converge the two long-lived env carriers to the marker — bounce limactl's
  ControlMaster when its frozen session env differs from a fresh connection
  (proof: stale mux made `limactl shell` chase the dead proxy), and set/unset
  systemd user-manager env with a `user@.service` restart fallback (proof:
  `unset-environment` returned 0 but values persisted on the old manager).
  Wired into create-vm after converge, before skill download; exposed as
  `lima-cli proxy sync-env`.

## 4. Verification (`scripts/verify-vm.sh` section 6)

- [x] 4.1 Proxy section: marker + four-level path status + guest config
  presence/absence triad + direct-outbound check when absent.
- [x] 4.2 Posture checks: `hostLoopback: false` enforced (old-template
  VMs SKIP with recreate hint).
- [x] 4.3 Isolation canaries: A gateway path → 000; B forced proxy pivot →
  relay 403 (no SSH banner); C LAN IP:<marker-port> refused (absent → skip
  probe) + loopback-only binds on marker port/7891.
- [x] 4.4 Env carriers (sync-env targets): `limactl shell` session env and
  systemd user-manager env must match the marker; stale → fail with
  `lima-cli proxy sync-env` hint.

## 5. Proof on real VM (acceptance)

> **Superseded by §8 re-proof** for anything touching the port layer
> (marker format, guest env URL, canary C, template rendering). The
> narrow-path mechanics proven here (relay fence, supervisor, anti-leak,
> env carriers) remain valid.

- [x] 5.1 Build `nin273-proof` from the new template with fixture up
  (proof run #2 succeeded after run #1 fixes: fstab marker path,
  supervisor for first-boot session kill).
- [x] 5.2 Path A: fixture log shows apt/npm/curl traffic (673 apt + 7 npm
  CONNECT + github skill download, zero direct); **stop fixture
  → guest `apt-get update` fails** (`Connection failed [IP:127.0.0.1:7890]`
  — no direct leak) → restart → works.
- [x] 5.3 Isolation: verify-vm canaries A (gateway 000) / B (SSRF fence 403,
  no SSH banner) / C (LAN refused + loopback-only binds) pass with tunnel up.
- [x] 5.4 First-boot session-kill survival: create log shows supervisor
  re-establishing after Lima's `terminate-user`; provisioning completes.
- [x] 5.5 Path B: fixture down → detect absent → ensure tears down →
  converge removes config → direct 200, zero stale state (verify-vm
  absent branch: 27/27 incl. session-env + user-manager checks).
- [x] 5.6 Idempotency: `ensure` twice → no-op; `sync-env` twice → no-op;
  `create-vm` on existing VM → converges cleanly (exercised ×4).
- [x] 5.7 sync-env bounce proof: master frozen with present env → absent
  transition → `stale ControlMaster (mux='http://127.0.0.1:7890' fresh='')`
  → bounced → verify 27/27.

## 6. Docs

- [x] 6.1 `guides/02` → `hostLoopback: false`; `guides/05` replace
  Clash-unlock scenario with proxy tunnel; VM↔VM table marked removed
  (isolation wins, Decision 5).
- [x] 6.2 `dev/docs/tech.md` network section; `decisions.md` D-004
  (narrow path + relay + supervisor + VM↔VM removal + upgradePackages off
  + DNS-rebinding/snapd/timer residuals + raw-limactl limitation).
- [x] 6.3 `agents/lima-cli/SKILL.md` security-principle bullet: template
  is `hostLoopback: false` + narrow proxy (was claiming `true`).

## 7. Close-out

- [x] 7.1 Post design-delta `[PLAN]` update on NIN-273 (relay,
  supervisor, dependency-skip, fstab marker, to_gib fix — all discovered
  during apply).
- [ ] 7.2 Post `[SUCCESS]` with proof summary (or `[ERROR]`/`[BLOCKER]`);
  set ReadyForReview; archive OpenSpec change after reviewer acceptance.

## 8. Rework per Decision (2026-12-02): `--proxy` only, no auto-detect

- [x] 8.1 Remove `proxy.sh detect` (the `nc -z` probe) →
  `proxy.sh marker <present|absent> [port]` with validation (1–65535,
  7891 reserved); marker stores `port=<N>`; `ensure`/`sync-env` hard-error
  on missing marker instead of probing; `load_marker_port` feeds relay
  upstream, `ssh -R` listener, data probe, sync-env expected env, status.
- [x] 8.2 `create-vm --proxy <port>`: parse+validate (clear error, no
  default/fallback), render `__NIN273_PROXY_PORT__` into template
  (absent → remove portForwards block), write marker before
  `limactl start`, patch existing instance `lima.yaml` portForwards.
- [x] 8.3 Template converge (system + user stages) reads `port=` from the
  marker for `PROXY_URL`; `present` without a valid port → anti-leak fail;
  no hardcoded `127.0.0.1:7890` left in converge/apt/profile/env writes.
- [x] 8.4 `verify-vm`: guest URL + session-env expectation + canary C
  LAN probe/bind list all derive from marker port; marker present without
  valid port → bad.
- [x] 8.5 `bin/lima-cli`: `--proxy` in create-vm flags help; `proxy detect`
  removed (pointing error); usage updated. `build-and-deploy` renders the
  template to its absent form on install (raw placeholder would fail
  `limactl template validate`).
- [x] 8.6 Docs: guides/02+05, `dev/docs/tech.md`, `decisions.md` **D-005**,
  `proxy-relay.py` header, template header comments.
- [x] 8.7 Re-proof matrix (fresh VM, fixture on NON-default port 9999):
  validation errors (`abc`/`0`/`65536`/`7891`), no-detect negative
  (fixture listening, no `--proxy` → marker absent, zero fixture traffic),
  `--proxy 9999` present path (fixture log + guest env show 9999),
  anti-leak (stop fixture → apt fails on 9999), isolation canaries,
  idempotency (ensure ×2, sync-env ×2, create-vm re-run), sync-env bounce,
  verify both directions.
