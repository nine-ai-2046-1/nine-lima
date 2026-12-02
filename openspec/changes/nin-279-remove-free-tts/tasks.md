# Tasks: nin-279-remove-free-tts

## 1. Template (`templates/hardened.yaml`)

- [x] 1.1 Remove the `mode: user` edge-tts block (venv + `pip install
  edge-tts` + `~/.local/bin/edge-tts` symlink + `edge-tts --version`
  self-verify) and the header's edge-tts claim; keep the
  `opencode --version` self-verify.
- [x] 1.2 Do NOT touch the `__NIN273_PROXY_PORT__` placeholder or the
  `# NIN273-PORTFORWARDS-START/END` markers.

## 2. Creation path (`scripts/create-vm.sh`)

- [x] 2.1 Remove the free-tts skill download step (`SKILL_URL` +
  guest `curl` retry loop + `head -3` check) and the `INSTALL_SKILL`
  variable.
- [x] 2.2 Remove the dead `--skip-tts-skill` flag (usage text + flag
  parse) — justification: a flag that controls nothing silently ignores
  the user; removal makes old invocations fail loud as unknown option.
- [x] 2.3 Drop edge-tts from the completion message; reword the
  sync-env comment that referenced the skill download (verify now runs
  right after); record the F-01 integrity-pin policy where the download
  used to be.

## 3. Verification (`scripts/verify-vm.sh`)

- [x] 3.1 Remove `check_cmd edge-tts` and section 2 (free-tts skill
  checks) only — node/npm/npx/python3/pip3/opencode/git and all
  NIN-273 sections untouched.
- [x] 3.2 Keep section numbering 0,1,3..7 (gap documented in-script) so
  the "section 6/7" cross-references in `dev/docs/*` and the
  nin-273/nin-280 changes stay correct.

## 4. Documentation & audit status

- [x] 4.1 `bin/lima-cli` usage, `agents/lima-cli/SKILL.md`,
  `guides/toc.md`, `README.md`: remove free-tts / edge-tts /
  `--skip-tts-skill` references (example VM names `tts-for-agent` →
  `my-app`).
- [x] 4.2 `dev/docs/tech.md`: component row, user-provisioning
  description, F-01 known-gap line, F-12 mapping note, free-tts gap
  bullet → resolved.
- [x] 4.3 `dev/docs/audit-security-risk-2026-12-01.md`: honest
  "resolved by NIN-279" status for F-01 (download gone; policy
  recorded) and F-13 (verify no longer requires them), gap/mapping rows
  annotated. Nothing else in the audit rewritten.

## 5. OpenSpec

- [x] 5.1 Change `nin-279-remove-free-tts`: proposal.md, design.md,
  tasks.md, `specs/config/vm-toolchain/spec.md` (ADDED delta),
  `.openspec.yaml`, README.md.
- [x] 5.2 `openspec validate nin-279-remove-free-tts` passes. NOT
  archived (archival only after reviewer acceptance).

## 6. Static proof

- [x] 6.1 `bash -n` on changed scripts (`create-vm.sh`,
  `verify-vm.sh`, `start-vm.sh`, `bin/lima-cli`).
- [x] 6.2 `limactl template validate` rc=0 on BOTH renders (present →
  port 9999 substituted; absent → portForwards block deleted), produced
  with `create-vm.sh`'s exact sed commands.
- [x] 6.3 Repo-wide grep for `free-tts` / `edge-tts` / `skip-tts`: every
  remaining hit listed and justified (audit history, removal-status
  notes, this change's own artifacts).

## 7. Live proof on a real VM (acceptance)

- [x] 7.1 Disposable VM: `bash scripts/create-vm.sh nin279-test
  --proxy 9999` (log `/tmp/nin279-create.log`) — marker stays
  `present`/`9999`, `for-verify` untouched.
- [x] 7.2 Absence proof inside the VM: `command -v edge-tts` empty; no
  `~/.config/opencode/skills/free-tts`; no
  `~/.local/share/venvs/free-tts`.
- [x] 7.3 Toolchain intact: node/npm/python3/opencode/git present;
  `bash scripts/verify-vm.sh nin279-test` → 0 failed, exact RESULT line
  recorded (fewer checks than the pre-removal 28 — honest count).
- [x] 7.4 Proxy path unbroken: outbound through the proxy still works
  (fixture log delta / guest HTTP 200) after the template edit.
- [x] 7.5 Cleanup: `limactl stop nin279-test && limactl delete
  nin279-test`; final shared state: marker `present` + `port=9999`,
  fixtures 7890/9999 alive, `for-verify` Running with
  `proxy.sh status for-verify` rc=0, `nin273-proof` Running.

## 8. Close-out

- [x] 8.1 Conventional commit + push to `origin dev/enhancement`.
- [x] 8.2 Post `[SUCCESS]` with per-acceptance-criterion evidence;
  status → ReadyForReview. OpenSpec change NOT archived (awaiting
  reviewer).
