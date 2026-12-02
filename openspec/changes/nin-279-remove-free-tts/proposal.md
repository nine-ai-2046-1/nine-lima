# Proposal: nin-279-remove-free-tts

## Why

NIN-279: "There is no need to install free-tts" — the current
`templates/hardened.yaml` still creates a `free-tts` venv and installs
`edge-tts`, `scripts/create-vm.sh` still downloads a third-party skill
from a mutable raw GitHub URL, and `scripts/verify-vm.sh` treats both as
required. This change also absorbs two NIN-263 audit dispositions
(D-003):

- **F-01 (High)**: the free-tts skill is fetched from
  `raw.githubusercontent.com/.../main/free-tts/SKILL.md` — a mutable
  `main`-branch URL with no SHA256, executed as agent instructions. Any
  remaining or future skill/tool download must be integrity-pinned, not
  only deleted in this one case.
- **F-13 (Info)**: `verify-vm.sh` hard-fails without `edge-tts` and
  checks the free-tts skill — removing the install without updating
  verify would break `create-vm` on every new VM.

## What Changes

- **`templates/hardened.yaml`**: delete the `mode: user` edge-tts block
  (venv creation, `pip install edge-tts`, `~/.local/bin/edge-tts`
  symlink, `edge-tts --version` self-verify) and the header claim. The
  `__NIN273_PROXY_PORT__` placeholder and `portForwards` markers are
  untouched — both render forms (present with a port, absent with the
  block deleted) still pass `limactl template validate`.
- **`scripts/create-vm.sh`**: delete the free-tts skill download step
  (`SKILL_URL` + guest `curl` retry loop) and the now-dead
  `--skip-tts-skill` flag; drop edge-tts from the completion message;
  reword the sync-env comment that referenced the skill download; record
  the F-01 integrity-pin policy where the download used to be (no
  download exists to pin — a future one must be, e.g. SHA256 like
  `install-lima.sh`).
- **`scripts/verify-vm.sh`**: remove `check_cmd edge-tts` and section 2
  (free-tts skill checks only). node/npm/npx/python3/pip3/opencode/git
  and every NIN-273 section stay. Section numbers 0,1,3..7 are preserved
  (gap documented in-script) so the existing "section 6 / section 7"
  cross-references in `dev/docs/*` and the nin-273/nin-280 OpenSpec
  changes remain correct.
- **Docs**: `bin/lima-cli` usage, `agents/lima-cli/SKILL.md`,
  `guides/toc.md`, `README.md`, `dev/docs/tech.md` — remove free-tts /
  edge-tts / `--skip-tts-skill` references (example VM names
  `tts-for-agent` → `my-app` in usage text); audit
  `dev/docs/audit-security-risk-2026-12-01.md` F-01 and F-13 get honest
  "resolved by NIN-279" status lines.
- **Proof**: a disposable VM `nin279-test` built with
  `create-vm.sh --proxy 9999` shows no edge-tts / skill / venv, green
  verification with fewer checks, and working outbound through the
  proxy; both template renders validate.

## No Sibling Fixes

- Does **not** uninstall free-tts/edge-tts from existing VMs
  (`nin273-proof`, `for-verify` were built with it — live, out of scope);
  the proof is about NEW VMs.
- Does not touch F-16 / `hostLoopback` guides (NIN-273/NIN-264 scope),
  other verify checks (node/python/opencode/...), the proxy marker,
  fixtures, or `for-verify`.
- Does not renumber the remaining verify-vm sections, does not archive
  any OpenSpec change, and introduces no new download of anything.

## Impact

- Affected specs: ADDED delta under
  `specs/config/vm-toolchain/spec.md`.
- Affected code: `templates/hardened.yaml`, `scripts/create-vm.sh`,
  `scripts/verify-vm.sh`; usage/help text in `bin/lima-cli`,
  `scripts/start-vm.sh` (examples only).
- Behaviour changes worth flagging: new VMs no longer ship `edge-tts`;
  `create-vm --skip-tts-skill` now fails as an unknown option (the flag
  controlled nothing once the install was gone); `verify-vm` runs fewer
  checks (28 → 26 with marker present — recorded honestly in the proof).
