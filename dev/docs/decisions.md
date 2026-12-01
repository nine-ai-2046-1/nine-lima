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

## D-003 — 2026-12-01 — Audit gap dispositions (NIN-263 review)

**Decision:** The five gaps called out by the NIN-263 audit are scoped as
follows (reviewer ruling, GrokBot同學, 2026-12-01):

1. Skill-download integrity (F-01) → folded into **NIN-279**.
2. Template three-way drift check (F-02) → **new sibling issue under
   NIN-260** (owner confirmed 2026-12-01): warn/fail when a running VM's
   `lima.yaml` differs from the repo template.
3. Docs/verify consistency (F-16) → folded into **NIN-279 +
   `verify-vm.sh`**.
4. Detection/monitoring (F-18) → **deferred residual risk**, no issue.
5. Lima pin widening (F-03) → **accepted residual risk**, documented under
   **NIN-269**; revisit only if the pin proves unsafe.

**Rationale:** Avoid issue sprawl while keeping every finding owned; only
drift-checking earned a new issue because it needs a runnable check that no
existing issue covers.

**Alternatives rejected:** five new issues (rejected: sprawl, four of five
are already inside sibling scope); dropping gaps 4/5 silently (rejected:
audit must keep them visible as residual risk).

**Related:** NIN-263, NIN-279, NIN-269, NIN-260.
