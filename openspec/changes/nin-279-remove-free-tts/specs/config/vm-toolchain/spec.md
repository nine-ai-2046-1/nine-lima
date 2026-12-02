# config/vm-toolchain

## ADDED Requirements

### Requirement: New VMs are provisioned without free-tts or edge-tts

The hardened template (`templates/hardened.yaml`) and the creation path
(`scripts/create-vm.sh`) SHALL NOT install or set up free-tts or
edge-tts in any form. This holds for BOTH render forms of the template
(marker `present` with a port, marker `absent` with the `portForwards`
block deleted).

#### Scenario: fresh VM has no free-tts artifacts

- **WHEN** a VM is created from the current template via
  `scripts/create-vm.sh <name> --proxy <port>`
- **THEN** inside the VM `command -v edge-tts` produces no path, and
  neither `~/.config/opencode/skills/free-tts` nor
  `~/.local/share/venvs/free-tts` exists (no venv, no `pip install
  edge-tts`, no `~/.local/bin/edge-tts` symlink, no skill file)

#### Scenario: creation path contains no skill download

- **WHEN** `scripts/create-vm.sh` and `templates/hardened.yaml` are
  searched for a skill download (URL fetch into the skills directory)
- **THEN** no such download exists — no `raw.githubusercontent.com`
  reference, no `SKILL_URL`, no `--skip-tts-skill` flag

### Requirement: Verification matches the intended end state

`scripts/verify-vm.sh` SHALL NOT require `edge-tts` or the free-tts
skill, and SHALL keep the unrelated toolchain checks (node, npm, npx,
python3, pip3, opencode, git). Verification of a newly built VM SHALL
pass without free-tts present.

#### Scenario: verify passes on a post-removal VM

- **WHEN** `scripts/verify-vm.sh <name>` runs against a VM built after
  this change
- **THEN** it exits `0` with `RESULT: <N> passed, 0 failed` and no check
  references `edge-tts` or the free-tts skill

#### Scenario: check count honestly reduced

- **WHEN** the verify output of a post-removal VM is compared with the
  pre-removal count (28 passed with marker present)
- **THEN** the new count is lower by exactly the removed checks (the
  edge-tts toolchain line and the skill section), and the RESULT line
  reports the new number rather than padding checks

### Requirement: No unpinned skill/tool download in the creation path

The creation path (`scripts/create-vm.sh`, `templates/hardened.yaml`)
SHALL NOT download third-party skills or tools from mutable URLs without
integrity verification. With the free-tts download removed, no download
remains; any download added in the future MUST be integrity-pinned
(e.g. SHA256, following `scripts/install-lima.sh`), and this policy
SHALL be recorded where such a download would be added.

#### Scenario: grep proves no mutable URL remains

- **WHEN** the creation path is searched for download URLs
- **THEN** no unpinned skill/tool URL remains in `create-vm.sh` or the
  template, and the integrity-pin policy comment exists at the former
  download site

### Requirement: Unrelated provisioning and rendering stay intact

Removing free-tts SHALL NOT change any other provisioning step: system
apt installs, `npm install -g @opencode/cli` (with marker-driven proxy
env), the `opencode --version` self-verify, the marker/anti-leak logic,
or the `__NIN273_PROXY_PORT__` / `portForwards` flag rendering. Both
rendered forms of the template SHALL pass `limactl template validate`.

#### Scenario: both render forms validate

- **WHEN** the template is rendered with `create-vm.sh`'s exact sed
  commands — `s/__NIN273_PROXY_PORT__/9999/g` (present) and deletion of
  the `# NIN273-PORTFORWARDS-START`…`END` block (absent)
- **THEN** `limactl template validate` exits `0` for each render

#### Scenario: toolchain still provisioned

- **WHEN** a fresh VM built from the edited template is checked
- **THEN** node, npm, python3, pip3, opencode and git are all present
  and outbound through the configured proxy still succeeds
