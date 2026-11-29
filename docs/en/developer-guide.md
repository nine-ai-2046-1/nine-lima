# nine-lima — Developer Guide

## Repo layout

```
docs/{en,zh-hk}/       functional · user-guide · developer-guide · server-setup
openspec/              project.md + changes/nin-233-agent-skill/{proposal,design,tasks,specs}
scripts/               install-lima · create-vm · verify-vm · install-skill
skills/nine-lima/      agent contract (SKILL.md + references/)
templates/             hardened.yaml (single source of truth)
tests/                 self-verify.sh (static guards, also runs in CI)
security/              audit reports (en + zh-hk)
.github/workflows/     static verification only (Linux runner, no VM)
```

## Script contracts

| Script | Input | Guarantees | Fails when |
|---|---|---|---|
| `install-lima.sh` | `LIMA_VERSION` env (default 2.3.0) | Tarball matches hardcoded per-arch SHA256, cross-checked with official sums | Non-Darwin, unknown arch, digest mismatch |
| `create-vm.sh` | `<vm-name>` + flags | Repo template installed (old one backed up), validated, VM started, skill pinned, provenance written, verification run | No `limactl`, missing template, opt-in patch not applied, download or digest failure |
| `verify-vm.sh` | `<vm-name>` | One line per check ID, `RESULT:` summary, non-zero exit on any FAIL | VM not running, any check FAIL |
| `install-skill.sh` | `--link`, `--target`, `--all`, `--list` | Idempotent install into opencode/claude/cursor (global or project) | Unknown target, missing SKILL.md |
| `tests/self-verify.sh` | none | Static assertions; prints `SELF-VERIFY: PASS/FAIL` | Any invariant, parity, PII or secret check fails |

Contract rules:

1. Every script is `bash` with `set -euo pipefail` and must work on macOS bash 3.2.
2. No `curl | bash`; every download is pinned and verified before use.
3. Script output is Cantonese; check IDs are ASCII and stable so docs and tests can match them.
4. `create-vm.sh` must end by calling `verify-vm.sh`; a VM that is not verified is not created.

## Template change policy

- `templates/hardened.yaml` is the only VM definition. Do not copy it into docs or the skill.
- Any change to it ships with: a design note in the current OpenSpec change, a new or updated
  check in `verify-vm.sh`, and a matching assertion in `tests/self-verify.sh`.
- Loosening a default (`hostLoopback`, mounts, `containerd`, networks) is a security change:
  it needs an audit finding update and a release-gate entry, not just a code edit.
- `minimumLimaVersion` must match the version pinned in `install-lima.sh`.

## Verification and tests

```bash
./tests/self-verify.sh       # static, no macOS required
./scripts/verify-vm.sh <vm>  # runtime, macOS + VM required
```

What static covers: bash syntax, optional shellcheck, YAML parse, template invariants, pin
presence, skill contract text, doc parity (file set + heading count), flag parity, check-ID
parity, removal of the legacy guide tree, PII and secret patterns, `.gitignore`, spec presence.

What static cannot cover: provisioning behaviour, actual mount enforcement, outbound network,
tool versions. Those require the E2E step and its captured transcript.

Adding a check: give it an ID in `verify-vm.sh`, add it to `docs/en/server-setup.md` and
`docs/zh-hk/server-setup.md`, and the parity test will hold you to it.

## Spec flow

OpenSpec, with pstack gates:

1. **explore** → `proposal.md` states the problem and what breaks without the change.
2. **spec** → delta specs under `specs/<capability>/spec.md` written before code, with
   `SHALL`/`MUST`/`MUST NOT` and `WHEN/THEN` scenarios.
3. **build** → implementation on a branch; `design.md` records options and rejections.
4. **verify** → static + runtime evidence, both pasted raw.
5. **review** → a zero-context reviewer checks the skill text against the acceptance criteria.

Conservative rule: if a requirement has no scenario, it has no test, so it is not a requirement.

## Documentation ownership

| Document | Owns | Must not duplicate |
|---|---|---|
| `functional.md` | capabilities, architecture, security model, limits | step-by-step commands |
| `user-guide.md` | all operator procedures and flags | internal design rationale |
| `developer-guide.md` | contracts, policy, tests, release flow | operator procedures |
| `server-setup.md` | guest-side provisioning, versions, check IDs, lifecycle | host installation steps |

Bilingual rule: `docs/en/` and `docs/zh-hk/` keep identical file names and the same number of
`##` sections; the Cantonese version may adapt examples but not drop content.

## Release checklist

- [ ] `tests/self-verify.sh` → `SELF-VERIFY: PASS`
- [ ] E2E on macOS: `create-vm.sh` + `verify-vm.sh` → `0 failed`, transcript attached
- [ ] Security audit checklist green, or every red item has an owner and date
- [ ] No PII, no secrets, no links to the legacy guide tree
- [ ] PR description links the Linear issue and the spec change
- [ ] Version pins unchanged or intentionally bumped (Lima, free-tts)

## Contribution rules

- Branch per issue (`baobao2046/nin-<n>-<slug>`), PR into `main`, no direct pushes.
- One logical change per PR; do not mix template hardening with doc rewrites unless the issue says so.
- Never weaken a verification check to make CI green; fix the cause.
- Do not add a dependency, daemon, or network listener without an audit note.
- Report failures with the check ID and raw output; screenshots of prose are not evidence.
