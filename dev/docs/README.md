# nine-lima — Development Docs

Working branch: `dev/enhancement`
Linear project: [Nine Lima enhancement](https://linear.app/nineai/project/nine-lima-enhancement-f369e0b4e03a)

## Purpose

Single place for technical and decision documentation produced while working
through the "Nine Lima enhancement" Linear project. Every issue should leave
traceable notes here so reviewers can follow without re-reading the code.

## Documents

| Document | Content |
|---|---|
| [tech.md](tech.md) | Technical overview: architecture, components, current state |
| [decisions.md](decisions.md) | Decision log: what we chose, why, and what we rejected |
| [nin267-reviewer-guide.md](nin267-reviewer-guide.md) | NIN-267 assumed-compromise command, matrix, and real-tailnet review gate |
| [agent-operating-notes.md](agent-operating-notes.md) | Maintainer/agent operating notes: build gotchas, verifier semantics, proxy policy (D-012), GitHub/Linear flow. **Read before starting work** |

## Conventions

- All documents in this folder are written in English.
- Decision entries are append-only, newest last, numbered (`D-001`, `D-002`, …).
- Each decision references the Linear issue(s) it came from.
- Findings from audits live in `dev/docs/` as their own `.md` file and are
  linked from `tech.md`.
- Project-specific operating knowledge (environment gotchas, accepted
  workarounds, workflow rules) goes to `agent-operating-notes.md`, not into a
  coding agent's memory (D-013).
