# Tasks

## 1. Diagnose host-sensitive path

- [x] 1.1 From the 13:42 log and the still-running or reconstructed `vm-1`, record the host CWD used during the failing `verify-vm`, the virtiofs mount source and guest mount path, and whether `$HOME/.ssh`, `$HOME/.config`, and `$PWD` exist or resolve to host data in the guest. Save a dated evidence file. Do not delete `vm-1` in this step if it still holds that state.
  - Diagnosis pointer (2026-12-05 14:18–14:19 Asia/Shanghai, live `vm-1`, not deleted; redacted summary `nin-392-evidence-20261205-141759-asia-shanghai`, no start-script secrets): `verify-vm.sh` `HOST_PATH_CHECK` forbids guest visibility of `$HOME/.ssh`, `$HOME/.config`, and host `$PWD`. virtiofs mounts host `~/lima-shared` at guest `/Users/magicfuture/lima-shared` (ro), so the guest has directory `/Users/magicfuture`. `.ssh`, `.config`, and `Documents` under that parent are absent. The 13:42 log names the start script under `test-2046/vm-1` and has no `cwd=` line. The same-day 12:34 log recorded `cwd=.../test-2046/vm-1`. lima-cli does not cd to the install dir and inherits the caller PWD; a Shell with no working_directory defaults to `$HOME` (`/Users/magicfuture`).
- [x] 1.2 Replay the same visibility probes with at least two recorded host CWDs: one under the start-script directory, and one at the home / virtiofs mount parent (or `$PWD` from the failing run). Prove or disprove the CWD-collision hypothesis with command output, not inference.
  - Replay on the same `HOST_PATH_CHECK` semantics: CWD `.../test-2046/vm-1` PASS; CWD `/Users/magicfuture` FAIL (collides with the virtiofs mount parent); CWD `/Users/magicfuture/lima-shared` FAIL; CWD `/tmp` FAIL. Guest `.ssh` / `.config` traversal already PASSed in the 13:42 log. Root cause: false positive from treating host `$PWD` as sensitive whenever that string exists in the guest. Not a host `.ssh` / `.config` leak.

## 2. Diagnose 7891 residual

- [x] 2.1 From the 13:42 log, `proxy.sh` ensure/status output, and a live or reconstructed host listen table, identify which process owned `127.0.0.1:7891` when the check failed, and whether lima-cli's tunnel/relay was supposed to be down for `marker=absent`. Save evidence. Do not start `vm-2` / `--proxy` unless this step cannot be proven without them.
  - Same evidence summary. `marker=absent`. `ensure[vm-1]` logged `no tunnel, no relay`. `~/.lima/nine-lima-proxy-relay.pid` was absent. `relay_up()` was only `nc -z -w1 127.0.0.1 7891`. Live listen table: `127.0.0.1:7891` owned by MuCloudCore (`MuCloud.app`), socks-port 7891, not lima-cli. `vm-2` / `--proxy` were not started.
- [x] 2.2 State the root cause in writing: leftover lima-cli relay, verifier misidentifying a foreign listener, or another proven cause. A guess is not enough to start the fix.
  - Leftover lima-cli relay: disproven (no pidfile, ensure already reported no relay). Proven cause: `proxy.sh status` treats any TCP 7891 listener as the SSRF relay, so MuCloud's socks port made `verify-vm` report an incomplete proxy path. The §6.1 `NEW_TMPL` / old-template skip did not fire and is out of scope.

## 3. Fix host-sensitive path

- [x] 3.1 Apply the smallest change that matches the proven cause and the modified `filesystem/host-lan-isolation` scenarios. Add or extend a rerunnable test that fails on the proven bug and passes after the fix.
  - `scripts/verify-vm.sh` `host_sensitive_paths_absent`: `$HOME/.ssh` and `$HOME/.config` still fail when present or symlinked. Host `$PWD` fails only when that path is host-backed (`virtiofs` / `9p` / NFS / SMB / SSHFS) outside the `~/lima-shared` allowlist. The virtiofs mount parent, the allowlisted share, `/tmp`, and other guest-local paths are not failures. Unclassified fstype fails closed. `tests/host-sensitive-path.sh` keeps the old existence check as a fixture that still false-fails those CWDs, then runs the functions and the base64 guest payload taken from `verify-vm.sh`.
- [x] 3.2 Prove the unit against the real artifact (scripted check and/or targeted `verify-vm` output). A self-report is not proof.
  - `bash -n scripts/verify-vm.sh` and `bash tests/host-sensitive-path.sh` passed (fixture false-fails mount parent / share / `/tmp`; production passes those and a missing project CWD; production still fails `.ssh`, `.config`, extra virtiofs, 9p, and a virtiofs of the mount parent). Live `verify-vm` on the operator Mac is unit 5, not this unit.

## 4. Fix incomplete proxy path

- [x] 4.1 Apply the smallest change that matches the proven cause and the modified `network/proxy` scenarios. Add or extend a rerunnable test that fails on the proven bug and passes after the fix. lima-cli MUST NOT tear down a foreign 7891 listener.
  - `scripts/proxy.sh` `relay_up` is true only when the pidfile and/or cmdline is `proxy-relay.py` on port 7891. `status` no longer treats a bare TCP 7891 listener as the SSRF relay. `stop_relay` / `start_relay` signal a pid only after that identity check. `relay_bound` (bind wait) requires `lsof` to show our pid, so a foreign listener is not "already up". `tests/proxy-relay-identity.sh` keeps `nc -z` as a fixture that still reports the port open.
- [x] 4.2 Prove the unit against the real artifact. A self-report is not proof.
  - `bash -n scripts/proxy.sh` and `bash tests/proxy-relay-identity.sh` passed against `scripts/proxy.sh`: marker `absent` + foreign 7891 (no pidfile) → status exit 0 and relay `no`; stale pidfile naming that listener → not killed; our pidfile or cmdline relay → status exit 1 even if the port is closed; our `ssh -R` tunnel → status exit 1 while the foreign port stays `no`; `ensure` on `absent` terminates our relay and tunnel and does not signal the foreign pid; marker `present` does not adopt or kill the foreign listener (`failed to start`). No socket was opened and no real process was signaled.

## 5. Live delivery gate

- [ ] 5.1 Install the branch `create-vm` / related scripts on the operator Mac (`c0646c17-e0c9-4032-a5e2-c6def14bd3f9`). Notify before using lima-cli / limactl. Keep a backup of the previously installed scripts. Keep old repro logs.
- [ ] 5.2 Stop and delete `vm-1` only after capturing current evidence if the last run failed. Recreate it with the original direct start script (no `--proxy`). `create-vm` MUST exit 0. The log MUST show finalizer success, and the guest MUST have `/var/lib/nine-lima/runtime-finalized`. Redact secrets in any report.

## 6. Open a PR, do not merge

- [x] 6.1 Commit and push from `main` `1e42db7`, open the PR, and return the PR URL to 指揮塔. Do not merge. Do not post to NIN-387. Do not include start-script secrets in the PR or Linear.
  - Branch `cursor/nin-392-create-vm-verify-exit-0-3ba2` from `1e42db7`. PR: https://github.com/nine-ai-2046-1/nine-lima/pull/10. Not merged. No Linear post. Unit 5 (live Mac `vm-1`) is still open.
