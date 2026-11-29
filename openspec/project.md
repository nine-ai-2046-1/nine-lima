# nine-lima — Project Context

## Purpose

Provision a **hardened, admin-free Ubuntu VM** on macOS with Lima, and give coding agents a
**prescriptive contract** they must follow instead of inventing their own Lima YAML.

One command (`scripts/create-vm.sh <vm-name>`) produces a working VM (Node, Python, opencode,
edge-tts, free-tts skill). One command (`scripts/verify-vm.sh <vm-name>`) proves the security
boundary still holds.

## Non-negotiables (security posture)

1. **Default deny.** Outbound NAT only, no bridged network, no LAN exposure, SSH bound to
   127.0.0.1, host loopback off by default.
2. **Single writable mount at most.** `~/lima-shared` is read-only; any writable output needs a
   documented unlock and human approval.
3. **No invented templates.** The only template is `templates/hardened.yaml`. Agents must not
   author, fork, or "simplify" it.
4. **No fabricated proof.** Success requires raw output of `verify-vm.sh` with 0 failures.
5. **No PII, no secrets** in the repo — it is public.

## Terms

| Term | Meaning |
|---|---|
| hardened template | `templates/hardened.yaml`, copied to `~/.lima/_templates/hardened.yaml` |
| one-shot | `scripts/create-vm.sh` end-to-end path (install template → start VM → skill → verify) |
| unlock | A deliberate, documented widening of the security boundary (see `docs/*/user-guide.md`) |
| proof artifact | Raw command output captured from the target machine, not a summary |
| E2E | Real macOS run of install + create + verify against a fresh VM |

## Conventions

- Shell: bash 3.2-compatible where possible (macOS default), `set -euo pipefail`.
- No `curl | bash`. Third-party artifacts are pinned by version **and** SHA256.
- Documentation lives in `docs/en/` and `docs/zh-hk/` with identical file names and heading
  structure; `docs/zh-hk/` is Cantonese (traditional script).
- Specs follow OpenSpec (proposal / design / tasks / delta spec) under `openspec/`.
- Verification follows pstack: prove it works, don't narrate it.

## Layout

```
docs/{en,zh-hk}/   functional / user-guide / developer-guide / server-setup
openspec/          project.md, changes/<change-id>/, specs/
scripts/           install-lima.sh, create-vm.sh, verify-vm.sh, install-skill.sh
skills/nine-lima/  agent skill (SKILL.md + references)
templates/         hardened.yaml (single source of truth)
tests/             self-verify.sh (static guards, runs in CI)
security/          audit reports (en + zh-hk)
```

## Verification model

| Gate | Where | Blocks |
|---|---|---|
| static self-verify | `tests/self-verify.sh` (CI + local) | merge |
| template integrity | `create-vm.sh` (`limactl template validate`) | VM creation |
| runtime proof | `verify-vm.sh` (must be 0 failures) | "done" claim |
| security audit | `security/` report + checklist | public release |
