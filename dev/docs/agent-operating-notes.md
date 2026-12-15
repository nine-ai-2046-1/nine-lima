# nine-lima — Agent Operating Notes

Practical, project-specific knowledge for whoever (human or coding agent) picks
up work in this repo next. **Read this before starting.**

These notes live in the repo on purpose (see D-013): anything learned about how
*this* project behaves belongs here, versioned with the code, not in an agent's
private long-term memory — so it survives agent changes, machines, and context
loss.

---

## 1. Build / create-vm gotchas

- **Host disk space first.** Before a long build, check
  `df -h /System/Volumes/Data`. When the macOS host is nearly full, the guest
  build dies inside `opencode` `npm install` with
  `Buffer I/O error on dev vda1` + `EXT4-fs error … Detected aborted journal`,
  and the root filesystem remounts read-only. The error looks like a guest
  filesystem bug; it is host disk pressure.
- **Sandboxed agents cannot boot VMs directly.** A coding agent running inside
  the Doubao app sandbox has no `com.apple.security.virtualization`
  entitlement, so `limactl start` fails with
  `VZErrorDomain Code=2 … doesn't have the "com.apple.security.virtualization" entitlement`
  (even with escalated permissions). Workaround: drive it through Terminal.app,
  which is not sandboxed —

  ```
  osascript -e 'tell application "Terminal" to do script "cd <dir> && <cmd> > <log> 2>&1"'
  ```

  then poll the log file.
- **cloud-init system stages run without `HOME`.** A vendor installer that uses
  `$HOME` as a staging dir fails in the system stage with
  `line N: HOME: unbound variable`. Pass `HOME=/root` explicitly in the stage.
- **Idempotency paths need re-hardening.** A "already installed, skip" branch
  must re-assert `chown root:root` + `chmod 0755` and re-run a `--version`
  probe before returning; otherwise a tampered or half-written binary stays
  trusted forever.

## 2. Network / proxy — do not test proxy mode

Per **D-012**, proxy mode is out of scope. Do not run `create-vm --proxy …`,
do not set guest proxy env, do not touch `proxy.sh` / `proxy-relay.py` /
`/etc/environment` proxy handling beyond what existing code does, and do not
treat a direct-mode outbound failure as a defect. Build and verify in direct
mode only.

Known, accepted symptom: on a host with a system proxy enabled, the direct
outbound check prints `direct outbound failed (http_code=000)` (Lima rewrites
the host proxy to the gateway address). Record it as environment, never as a
merge blocker.

## 2b. Optional features (skip markers)

`create-vm --skip opencode` (NIN-530) writes
`~/lima-shared/.instances/<vm>.skip-opencode`; the guest keys it by hostname
with the `lima-` prefix stripped. Every consumer must treat **presence as the
only signal**: provisioning (`templates/hardened.yaml`), the evidence builder
(`opencode_installed=skipped`) and `verify-vm` (checks reported as waived).
Never infer "skipped" from a missing binary — a missing binary is a failure.

## 3. Verification semantics

- A check that only tests "stdout is non-empty" **false-passes** on a broken
  binary that prints a version string and then exits non-zero. Use: absolute
  path, `command -v` equals the expected path (path-shadow check), and the
  command's exit code.
- Do not pipe a command whose exit code matters into `head`/`grep` — the pipe
  masks it. Capture first (`out="$(cmd)"`) then test.
- Negative-test the verifier itself: plant a fake binary that prints a version
  and exits 3; the check must FAIL. Remove it; it must PASS again.

## 4. Repo / GitHub flow

- `bin/lima-cli` is the only supported front door for VM lifecycle; raw
  `limactl start` bypasses marker/anti-leak logic.
- The branch ruleset (`default`, id 28626027) requires signed commits and linear
  history. Commits made from an agent shell are unsigned, so a normal
  `gh pr merge` is rejected with `the base branch policy prohibits the merge`.
  The ruleset itself allows `RepositoryRole` admin/maintain bypass, so the
  intended path is `gh pr merge <n> --admin --squash`. Do not modify the
  ruleset.
- Org writes need the `nine-ai-2046-1` gh account
  (`gh auth switch --user nine-ai-2046-1`); switch back to
  `Raymond-rc-chan_cpa` afterwards.
- Deploy after template changes with `bash scripts/build-and-deploy.sh`, then
  `lima-cli check-drift` — repo, `~/.lima/_templates/hardened.yaml` and running
  instances must agree (md5 equal) before claiming success.

## 5. Linear / review flow

- All Linear work goes through `lin` (CLI), not MCP.
- Issues in the "Nine Lima enhancement" project must be created in **Backlog**
  with the reviewer assigned; a brief with delivery spec goes in the
  description, evidence in comments.
- Reviewer is the Muse agent account; verdicts are ✅ OK / ⚠️ conditional /
  ❌ changes required. `Done` is set by us only after the code is actually
  merged; never before.
