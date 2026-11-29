# Tasks — NIN-233 agent skill for the hardened Lima VM

Legend: **A** = hands-on work, **B** = non-code landing, **C** = verification.

## A. Build

- [x] A1 OpenSpec change scaffold (`proposal.md`, `design.md`, `tasks.md`, three delta specs)
- [x] A2 `templates/hardened.yaml`: `hostLoopback: false`, `minimumLimaVersion: 2.3.0`
- [x] A3 `scripts/install-lima.sh`: per-arch hardcoded SHA256, cross-check, Darwin guard
- [x] A4 `scripts/create-vm.sh`: Darwin guard, `--allow-host-loopback`, provenance marker,
      pinned free-tts (commit + SHA256), fail closed
- [x] A5 `scripts/verify-vm.sh`: check IDs V0–V9, S1–S5, N1–N2, T1–T8, A1; WARN accounting
- [x] A6 `scripts/install-skill.sh`: opencode / claude / cursor, `--link`, `--list`
- [x] A7 `skills/nine-lima/`: SKILL.md + commands / unlock-policy / troubleshooting
- [x] A8 `docs/en/` + `docs/zh-hk/`: functional, user-guide, developer-guide, server-setup
- [x] A9 `tests/self-verify.sh`: syntax, YAML, invariants, parity, PII, secrets, hygiene
- [x] A10 `.github/workflows/verify.yml`
- [x] A11 `SECURITY.md` + `security/2026-11-29-audit.{en,zh-hk}.md`
- [x] A12 Retire the legacy guide directory after folding content into `docs/`
- [x] A13 `.gitignore` replaced (was Cargo boilerplate)
- [x] A14 `README.md` bilingual entry point

## B. Non-code landing

- [x] B1 Security posture decisions recorded in `design.md` (D5–D7) and audit A-01…A-12
- [x] B2 Unlock policy published (skill reference + user guide table)
- [x] B3 Public-release checklist written with owners for accepted risks
- [ ] B4 Linear sub-issues created under NIN-233, assigned to 深圳豆包同學
- [ ] B5 PR description links NIN-233, the spec change, and the E2E transcript

## C. Verification

- [x] C1 `bash -n` clean on all scripts
- [x] C2 `tests/self-verify.sh` → `SELF-VERIFY: PASS` (local, Linux container)
- [ ] C3 macOS E2E: `create-vm.sh` on a fresh VM, `verify-vm.sh` → `0 failed`
- [ ] C4 Template drift test: edit `~/.lima/<vm>/lima.yaml`, confirm `V9-template-provenance` FAILs
- [ ] C5 Read-only test: guest write to share is rejected (`S2-shared-ro`)
- [ ] C6 Opt-in test: `--allow-host-loopback` produces WARN, not PASS (`V5-host-loopback`)
- [ ] C7 Skill install idempotency on macOS
- [ ] C8 Zero-context review: fresh agent given only `SKILL.md` reproduces the workflow

## Execution log

| Date | What was actually done | Artefact |
|---|---|---|
| 2026-11-29 | Spec + template + scripts + skill + docs + tests + audit drafted on branch | `baobao2046/nin-233-agent-skill` |
| 2026-11-29 | `tests/self-verify.sh` run locally | output in PR |
| 2026-11-29 | macOS E2E | `verify-vm.sh` transcript in PR |
