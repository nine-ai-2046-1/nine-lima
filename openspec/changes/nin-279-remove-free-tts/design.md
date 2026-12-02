# Design: nin-279-remove-free-tts

## Context

Three coupled surfaces installed/checks free-tts at the current HEAD:

1. `templates/hardened.yaml` `mode: user` provision —
   `python3 -m venv ~/.local/share/venvs/free-tts` →
   `pip install edge-tts` → `ln -sf …/edge-tts ~/.local/bin/edge-tts`
   → `edge-tts --version` self-verify (runs on every new VM, every
   cloud-init provisioning pass).
2. `scripts/create-vm.sh` step 4 — downloads
   `SKILL_URL="https://raw.githubusercontent.com/OpenMinis/MinisSkills/main/free-tts/SKILL.md"`
   into `~/.config/opencode/skills/free-tts/` inside the guest (retry ×3,
   no checksum = audit **F-01**), gated by `--skip-tts-skill`.
3. `scripts/verify-vm.sh` — `check_cmd edge-tts` (hard FAIL when
   missing) plus section 2 checking the skill file/frontmatter (audit
   **F-13**: removal without the verify update breaks `create-vm`).

Constraints that shaped the change:

- The template is **flag-rendered** (`__NIN273_PROXY_PORT__` /
  `# NIN273-PORTFORWARDS-START…END`): the edit must not disturb the two
  sed renders `create-vm.sh` runs, and both rendered forms must still
  pass `limactl template validate`.
- `verify-vm.sh` sections are cross-referenced by number elsewhere:
  "section 6" (nin-273 change docs) and "section 7" (drift check —
  `dev/docs/tech.md`, `dev/docs/decisions.md` D-003, nin-280 change).
- A human is live on this host: proof must use a disposable VM with
  `--proxy 9999` so the global marker stays `present`/`port=9999`;
  `for-verify` and the fixtures are untouchable.

## Decision: remove outright, do not pin or keep inert

**Subtract before adding.** The issue's premise is that free-tts is not
needed, so:

- F-01 is resolved by deleting the **only** skill/tool download in
  `create-vm.sh`/the template: there is no mutable URL left to pin.
  Pinning a download we do not want would preserve an unwanted
  supply-chain surface just to satisfy a checksum habit.
- The F-01 *policy* for future work is recorded as a comment exactly
  where the download used to be (`create-vm.sh`, next to the verify
  step): any future skill/tool download must be integrity-pinned (e.g.
  SHA256, following `install-lima.sh:36-51`). There is nothing to
  automate — no download exists.
- `--skip-tts-skill` is **removed**, not kept inert: a flag that
  controls nothing silently ignores the user (and would have implied the
  skill still installs by default). Removing it makes an old invocation
  fail loud as an unknown option; `bin/lima-cli` passes flags through
  untouched, so no other code referenced it.
- `verify-vm.sh` loses exactly the free-tts surface: the `edge-tts`
  toolchain line and section 2. The unrelated toolchain checks
  (node/npm/npx/python3/pip3/opencode/git) and all NIN-273 proxy
  sections are untouched.

## Decision: keep the section-number gap

Section 2 is deleted and the remaining sections are **not** renumbered
(0, 1, 3, 4, 5, 6, 7), with a one-line English comment in `verify-vm.sh`
explaining the gap. Renumbering would invalidate at least six live
cross-references, three of them inside other issues' OpenSpec change
artifacts (`nin-273`, `nin-280`) that this issue must not rewrite. A
documented numbering gap is cheaper than coordinated doc churn across
issues.

## Alternatives rejected

- **Keep the install, add a SHA256 pin (F-01 literal reading):**
  rejected — the issue says do not install it at all; pinning keeps dead
  weight in every new VM.
- **Keep `--skip-tts-skill` as a deprecated no-op:** rejected — see
  above; silent no-ops are worse than an unknown-option error.
- **Renumber verify-vm sections contiguously:** rejected — breaks
  "section 6/7" references in `dev/docs` and sibling change docs.
- **Uninstall from `nin273-proof`/`for-verify`:** rejected — out of
  scope and unsafe (they are live proof/human VMs); the acceptance
  criterion is about *newly built* VMs.
- **Leave the audit F-01/F-13 lines untouched:** rejected — the audit's
  "still present at HEAD" status would become false; statuses are
  updated honestly (resolved by NIN-279, with what remains).

## Proof plan (`principle-prove-it-works`)

1. `bash -n` on every changed script; `limactl template validate` on
   both renders (present → port substituted, absent → block deleted),
   produced with `create-vm.sh`'s exact sed commands.
2. `bash scripts/create-vm.sh nin279-test --proxy 9999` (marker stays
   `present`/`9999`): inside the VM `command -v edge-tts` empty, no
   `~/.config/opencode/skills/free-tts`, no
   `~/.local/share/venvs/free-tts`; node/python/opencode/git present;
   `verify-vm.sh nin279-test` → 0 failed with the exact RESULT line
   (fewer checks than the old 28 — recorded, not hidden); outbound
   through the proxy still works.
3. Cleanup: `limactl stop` + `delete nin279-test`; marker re-checked
   `present` + `port=9999`, fixtures alive, `for-verify` untouched.
