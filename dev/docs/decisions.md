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

## D-004 — 2026-12-01 — start-vm is the only proxy switch

**Decision:** `lima-cli start-vm [name] [--proxy PORT]` (and the `start-vm`
wrapper) is the way to start these VMs. `--proxy PORT` is optional. The
guest then sends outbound traffic through the proxy already listening on
the host's `127.0.0.1:PORT`. The guest sees `http://127.0.0.1:18080`, and
SSH reverse-forwards that guest port to the host port. `hostLoopback`
stays `false`. While proxy mode is on, a guest egress firewall accepts
only loopback, so apt, npm, curl, and a process that ignores the proxy
variables cannot open a direct socket. Without `--proxy`, start-vm removes
that firewall and the proxy files. Nothing probes port 7890 or any other
port. `propagateProxyEnv` is false, so a host `http_proxy` is not copied
in. `limactl start` does not change this policy and does not open the tunnel.

If Lima rejects `hostLoopback: false` (qemu, not vz), start-vm records
that once, starts with `hostLoopback: true`, and still installs the guest
firewall. It does not retry `false` on every later start.

**Rationale:** The old template set `hostLoopback: true` so a guest could
reach a Clash proxy on `127.0.0.1:7890`. That also opened the host's other
loopback ports. Provisioning tried the direct network first. Both conflict
with "the flag is the only switch" and with isolation.

**Alternatives rejected:** Keep `hostLoopback: true` and firewall nothing
(rejected: lateral access). Auto-detect a proxy on 7890 (rejected: Nine
withdrew that design). Expose the proxy on `0.0.0.0` or the LAN (rejected:
the proxy must stay on localhost). A gvproxy expose on the shared user-v2
gateway (rejected: every guest would see it, and vz does not use that
shared daemon for this knob).

**Coordination:** Direct-mode LAN blocking stays with NIN-271. This change
does not add that firewall when `--proxy` is omitted. NIN-264 and NIN-267
keep the rest of the isolation work. The only new guest-to-host path is
the one reverse-forwarded port.

**Related:** NIN-291, NIN-273, NIN-264, NIN-267, NIN-271.
