# Change: Agent skill for the hardened Lima VM (NIN-233)

## Why now

The repo ships a hardened template, install/create/verify scripts, and five Cantonese guides.
What it does **not** ship is a contract a coding agent can follow. In practice an agent handed
"make me a VM" will write its own `lima.yaml` (usually with a writable home mount, host
loopback on, or the QEMU driver), skip verification, and report success it never proved. The
repo is already public, and the guides still contain a real macOS username, a LAN IP and a live
SSH port — a privacy leak that a public release gate should have caught.

## What changes

1. **Agent skill** `skills/nine-lima/` — prescriptive workflow that forces the repo's scripts and
   template, forbids hand-authored YAML, and requires runtime proof.
2. **Four document types × two languages** — `docs/{en,zh-hk}/functional.md`,
   `user-guide.md`, `developer-guide.md`, `server-setup.md`. The legacy guide directory is retired after
   content is folded in.
3. **Security hardening** — `hostLoopback` defaults to `false` with an explicit opt-in; third-party
   downloads pinned by commit + SHA256; template/script drift checks.
4. **Self-verification** — `scripts/verify-vm.sh` extended (template hash, mount writability, SSH
   bind, host-loopback posture), plus `tests/self-verify.sh` static guards and CI.
5. **Security audit** — threat model, challenge section, findings with severity, remediation,
   public-release readiness checklist, in English and Cantonese.
6. **Spec flow** — this OpenSpec change: proposal, design, tasks, delta specs
   (`agent-skill`, `documentation`, `security`).

## Scope

In scope: macOS hosts (arm64 + x86_64), Lima ≥ 2.3.0, the repository content, the agent skill,
documentation, tests, audit.

Out of scope: Windows/Linux hosts, GUI tooling, Docker/containerd enabled by default (remains a
documented unlock), CI that actually boots a VM (GitHub runners are Linux; E2E stays a macOS
step with captured proof).

## Acceptance criteria

- [ ] `skills/nine-lima/SKILL.md` exists, has valid frontmatter, and names `create-vm.sh`,
      `verify-vm.sh`, and the "never author your own YAML" rule.
- [ ] `scripts/install-skill.sh` installs the skill into opencode / claude / cursor skill dirs.
- [ ] `docs/en/` and `docs/zh-hk/` each contain exactly the four documents, same headings.
- [ ] No real macOS account name, no private LAN address, no live SSH port, no host home path
      in the tree.
- [ ] `hostLoopback` default is `false`; `--allow-host-loopback` is an explicit opt-in.
- [ ] `install-lima.sh` pins SHA256 for both architectures; `create-vm.sh` pins the free-tts
      skill by commit + SHA256 and fails closed on mismatch.
- [ ] `tests/self-verify.sh` passes locally and in CI (bash syntax, YAML, skill invariants,
      doc parity, PII/secret scan).
- [ ] `verify-vm.sh` returns 0 failures on a fresh VM created by `create-vm.sh` on macOS (E2E
      proof captured in the PR).
- [ ] `security/` audit report exists in both languages and its checklist is green or each red
      item has an owner.

## pstack gates for this change

| Gate | Evidence required |
|---|---|
| explore | this proposal + `design.md` (options and rejections) |
| spec | delta specs in `specs/` written before code |
| build | scripts/skill/docs committed on the branch |
| verify | `tests/self-verify.sh` output + `verify-vm.sh` output + E2E transcript |
| review | zero-context review of the skill against the acceptance criteria |

## Risk if not done

Agents keep producing unhardened VMs (writable host mounts, host loopback, QEMU), which
silently voids the security model the guides advertise. The public repo keeps leaking host
identifiers. The docs claim a 19-check suite that does not exist in the repo.
