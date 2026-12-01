# Proposal: nin-263-security-audit

## Why

The "Nine Lima enhancement" project plans security fixes across NIN-264..269,
network work across NIN-270..273, and app-setup work across NIN-274..279. No
one has yet established what the current risks actually are on
`dev/enhancement`, which findings those sibling issues already cover, and
which gaps nobody has scoped. Without that baseline, the fixes cannot be
prioritised and the project cannot show residual risk after completion.

## What Changes

- Produce a written security and risk audit of nine-lima as it stands on
  `dev/enhancement`: VM creation (`bin/lima-cli`, `scripts/create-vm.sh`,
  `scripts/install-lima.sh`), VM configuration (`templates/hardened.yaml`,
  deployed `~/.lima/_templates/hardened.yaml`), app install and setup
  (provisioning scripts, `scripts/build-and-deploy.sh`,
  `scripts/verify-vm.sh`, `agents/lima-cli/SKILL.md`, `guides/`).
- Every finding carries: attack surface / trust boundary / residual risk
  classification where relevant, a severity (Critical/High/Medium/Low/Info),
  evidence from the actual branch or a real VM, and a mapping to the sibling
  issue that fixes it — or an explicit gap call-out when no issue covers it.
- Deliverable: `dev/docs/audit-security-risk-2026-12-01.md`, linked from
  `dev/docs/tech.md`.

## No Code Changes

This change writes documentation only. No fix from the sibling issues is
implemented here (per the issue description).

## Impact

- Affected specs: none (`skip_specs: true` — docs-only change).
- Affected code: none.
- Affected docs: new `dev/docs/audit-security-risk-2026-12-01.md`;
  `dev/docs/tech.md` gains a link.
