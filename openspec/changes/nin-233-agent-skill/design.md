# Design: Agent skill for the hardened Lima VM

## Decision summary

| # | Question | Decision | Rejected because |
|---|---|---|---|
| D1 | What shape is the skill? | Script-backed, prescriptive contract (`skills/nine-lima/SKILL.md` + repo scripts) | A prose "best practice" skill is advisory; agents drift under pressure. A guard needs an executable gate. |
| D2 | Where does the template live? | Only `templates/hardened.yaml`; `create-vm.sh` installs a byte-identical copy | Shipping a second copy inside the skill guarantees drift and a second source of truth. |
| D3 | How does the skill enforce it? | Hard rules + fixed command order + proof requirement + `tests/self-verify.sh` invariant test | Trusting the agent's self-report; no way to detect a rewritten template. |
| D4 | Docs layout | `docs/{en,zh-hk}/` × 4 document types, identical filenames/headings | One giant bilingual doc; a duplicated guide tree. Both rot faster and hide drift. |
| D5 | `hostLoopback` default | `false`; unlock via `--allow-host-loopback` | Current `true` default contradicts "default deny" and exposes every host loopback service (Clash proxy, local DBs) to any compromised guest. |
| D6 | Third-party pinning | Cairo: Lima tarball pinned per arch; free-tts SKILL.md pinned by commit + SHA256, fail closed | Verifying a `SHA256SUMS` fetched from the same origin only proves transport integrity, not publisher intent; unpinned `main` is a moving target. |
| D7 | Verification coverage | Static (CI) + runtime (`verify-vm.sh`) + E2E on macOS with transcript | Adding checks nobody runs; claiming coverage that the script does not implement. |
| D8 | Script output language | Keep Cantonese operator messages (user's working language), docs carry the English equivalent and the exact check list | Rewriting all output to English adds churn without user value; the audit relies on check IDs, not prose. |

## Architecture

```
                 macOS host (no admin)
┌──────────────────────────────────────────────────────────────┐
│ agent ──reads──> skills/nine-lima/SKILL.md                   │
│         │                                                    │
│         └─runs──> scripts/install-lima.sh   (pinned tarball)  │
│                   scripts/create-vm.sh      (template + VM)   │
│                   scripts/verify-vm.sh      (proof, 0 fail)   │
│                        │                                     │
│                        └──> limactl ──> VM (Ubuntu, vz, NAT)  │
│                                          ├ read-only ~/lima-shared
│                                          ├ no host loopback (default)
│                                          └ no LAN ingress            │
└──────────────────────────────────────────────────────────────┘
```

The skill never re-implements provisioning. It is a **router plus a gate**: pick the right
script, run it in the right order, refuse to skip the proof step, and refuse unlock requests
that are not in the documented list.

## Skill anatomy

| File | Role |
|---|---|
| `SKILL.md` | Frontmatter + hard rules + workflow + failure playbook + proof contract |
| `references/commands.md` | Exact command table (no prose duplication) |
| `references/unlock-policy.md` | The only allowed widenings + approval protocol |
| `references/troubleshooting.md` | Symptom → action, no "just disable the firewall" advice |

Skill rules are written as **MUST / MUST NOT** so `tests/self-verify.sh` can assert their
presence and the reviewer can check them mechanically.

## Guard design (why an agent cannot quietly do its own thing)

1. `create-vm.sh` copies the repo template over any existing one, backs up the old copy,
   then runs `limactl template validate`. A hand-edited template on the machine is overwritten
   on every run — the repo wins.
2. `verify-vm.sh` re-reads the **live** `~/.lima/<vm>/lima.yaml`, compares its SHA256 with
   `templates/hardened.yaml`, and fails on drift. A VM built from an invented YAML cannot
   produce a clean proof.
3. `tests/self-verify.sh` asserts the invariants of the skill text itself (mentions the scripts,
   forbids YAML authoring, states the supported platform), so a future edit that softens the
   contract fails CI.
4. The skill's completion contract requires **raw output**, which makes "I set it up, trust me"
   structurally non-compliant.

## Security posture changes

| Item | Before | After |
|---|---|---|
| `hostLoopback` | `true` (all guests can reach every host loopback port) | `false`; `--allow-host-loopback` opt-in prints a warning and records the choice |
| free-tts skill | `main` branch, downloaded at runtime | commit `70280f9…`, SHA256 `30f691f0…`, mismatch aborts |
| Lima tarball | arm64 pinned only | arm64 + x86_64 pinned |
| PII | real username, LAN IP, SSH port in the legacy guide tree | removed; `tests/self-verify.sh` fails on those patterns |
| Docs claims | "19 項測試" suite that is not in the repo | docs generated from the actual check list; test enforces parity |

## Assumptions and doubts (write them down while they are true)

- Assumption: the macOS host has working outbound HTTPS without a proxy. The template still
  falls back to host proxy only when `--allow-host-loopback` was chosen; otherwise direct only.
  If a user is behind a mandatory proxy, the fix is a documented unlock, not a silent default.
- Assumption: `limactl template validate` catches structural mistakes in the template. It does
  not validate provisioning scripts; that is why the E2E run is mandatory and not optional.
- Doubt: pinning `opencode-ai` would make builds reproducible, but the current template installs
  `latest`. A pinned version can break `opencode debug skill`. Kept as a documented risk (R5
  in the audit) rather than a silent change in this PR.
- Doubt: `upgradePackages: true` makes boot non-deterministic (upgrades during first boot). It
  improves patch latency, which is the stated security goal, so it stays — with the risk written
  down instead of hidden.

## Mid-change corrections

None yet. If the E2E run forces a change (e.g. VM cannot reach npm without host proxy), record
it here with the date and the evidence, do not silently edit the design.
