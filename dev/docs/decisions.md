# nine-lima — Decision Log

Append-only. Newest last. Format: `D-NNN`, date, decision, rationale,
alternatives rejected, related issues.

---

## D-001 — 2026-12-01 — Work through the Linear project with per-issue OpenSpec flow

**Decision:** Each issue in the "Nine Lima enhancement" project is handled
with the full OpenSpec cycle (explore → propose → apply → archive), one issue
at a time, with plan/result comments posted on the issue using `[TAG]` prefixes
(`[PLAN]`, `[QUESTIONS]`, `[BLOCKER]`, `[SUCCESS]`, `[ERROR]`), and the issue
status kept in sync with real progress.

**Rationale:** Reviewer traceability: plan visible before work, outcome
visible after, status reflects reality.

**Alternatives rejected:** One big explore for the whole project (rejected:
loses per-task focus, hard to review); working silently and reporting only at
the end (rejected: no intermediate checkpoints).

**Related:** project-wide practice, set by project owner.

## D-002 — 2026-12-01 — Documentation lives in `dev/docs/`

**Decision:** Technical overview (`tech.md`) and decision log (`decisions.md`)
are kept in `dev/docs/` on `dev/enhancement`, updated as issues complete.
Audit reports and other per-issue deliverables are separate `.md` files in the
same folder, linked from `tech.md`.

**Rationale:** Reviewers need a single place to follow state without reading
code; keeping it on the working branch keeps it versioned with the work.

**Related:** project-wide practice, set by project owner.
