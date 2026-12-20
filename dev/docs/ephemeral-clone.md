# Ephemeral clone factory — clone-vm / pull / destroy (NIN-782)

Status: implemented in the Rust orchestration layer, **stub/fixture
verified only. Mac real-machine behaviour is NOT verified** (no
`limactl` in the build environment): true CoW timing/`du` curve, real
clone boot, and real Tailscale state transitions remain Mac checks
(list at the end). Stacked on NIN-783 batch 1 (`a751593`); envelope
`lima-cli/1`, exit codes and health schema are unchanged.

## Model

```
base VM (provisioned + finalized, nine-lima-base marker)
  -> lima-cli clone-vm base job1 [--start]     # Lima CoW, seconds
  -> agent works in job1
  -> lima-cli pull job1 ~/work/result.txt ./result.txt
  -> lima-cli destroy job1 --pull ~/work/...=./... --confirm-name job1
```

Clone semantics are **restore-as-is under a new name** (owner v2,
2026-12-20; the earlier pristine-golden + identity-reset brief is
void): storage, OpenCode conversation context, `gh`/linear tokens and
installed tooling travel with the clone, so no re-login is needed.
There is no identity reset and no secret scrubbing. Tailscale is the
only thing that cannot travel (identical node identity would fight),
handled by the one-shot reauth narrow gate below.

Skip-converge is a precondition for the loop to feel ephemeral: Lima
re-runs provision every boot, so without NIN-781 `--fast-start` (and
the NIN-783 batch-2 `start` narrowing that exposes it) a clone boot
still converges for minutes. `clone-vm --start` therefore does a plain
`limactl start` today and does **not** claim fast readiness; agents
wait on `wait-ready` (health ok). Wiring `--fast-start` into the clone
start path lands with the start-verb work, not here.

## clone-vm SRC DST

Single preflight (`limactl list` once; no automatic collision
hunting — the operator lists and picks names):

| Case | Result |
|---|---|
| empty name / SRC == DST | warning + abort (VALIDATION 5) |
| SRC not found | abort, hint `lima-cli list` (NOT_FOUND 4) |
| DST already exists | abort, never overwrite (PRECONDITION 3) |
| SRC Running, no `--stop-source` | abort (PRECONDITION 3) |
| SRC Running, `--stop-source` | confirm gate, `limactl stop SRC`, then clone |

Then `limactl clone SRC DST --tty=false` (Lima CoW on APFS), then the
clone-source markers are written (below). `--start` boots the clone;
`--reauth` implies `--start`. `--dry-run` prints the plan after
preflight and mutates nothing.

### Tailscale reauth narrow gate (approved scope, D-779-B)

Only a clone's **first boot**, only with both conditions:

1. Host writes `~/.lima/DST/nine-lima-clone-source`
   (`source=`/`destination=`/`cloned_at_epoch=`) plus a guest-visible
   twin `~/lima-shared/.instances/DST.clone-source` — the guest cannot
   see `~/.lima/<name>`; the read-only lima-shared mount is the
   established marker channel (cf. D-014 skip markers). The guest
   cannot delete the shared twin, so one-shot-ness is enforced
   guest-side by a consumed record (below) and host-side by deleting
   both markers after a successful key handoff.
2. Start uses `limactl start DST --set .param.nine_clone_reauth=true`
   (template default `param.nine_clone_reauth: "false"`; guest sees
   `PARAM_NINE_CLONE_REAUTH`).

Guest root provision (Stage C, after proxy converge, before apt):
param true + marker present + not consumed → check BackendState:
`Running` refuses (would steal the inherited node), `Stopped` runs
`tailscale logout` first (clears the inherited node from the
tailnet), `NeedsLogin` needs no logout, anything else refuses.
Then writes `/var/lib/nine-lima/clone-reauth-{pending,consumed}`
(0600). Param true without marker refuses the boot step; consumed
already present means a leftover param and is ignored. A base VM
created before this template change has no gate in its guest image:
the param is inert and the key handoff fails loudly against the old
finalized-refusal helper — rebuild the base to use reauth.

Key injection: `--tailscale-auth-key-stdin` or
`--tailscale-auth-key-file F` (file must be 0600; argv keys are
SECURITY_REFUSED as everywhere). After start, the host pipes the key
on stdin to `nine-lima-tailscale-auth --reauth` in the guest. The
helper re-checks pending + shared marker, accepts only
`NeedsLogin`/`Stopped`, stores the key only in a `/run` temp file,
runs `tailscale up --auth-key=file:...`, reconciles no-public
(funnel/serve are never reopened), clears pending. Without a key,
`--reauth` leaves state `pending-key` (guest logged out, awaiting a
key); markers are retained. A mother that never had a Tailscale key
clones as-is — no `--reauth` needed.

**Unresolved (Mac spike):** the key handoff runs via
`limactl shell DST -- sudo -n ...`, but a finalized clone has runtime
sudo revoked, so on a real Mac this step may fail closed with
`key-handoff-failed` (clone created and started, guest NeedsLogin,
markers retained) until the delivery channel is proven. Alternatives
(key file on the shared mount; a dormant path-triggered root unit)
were rejected for now: the first puts a secret where every guest can
read it, the second is a standing root service, both outside the
approved scope. This needs an owner decision after Mac evidence.

## pull NAME GUEST_PATH HOST_PATH

`limactl copy -r NAME:GUEST_PATH HOST_PATH` (guest path absolute or
`~/...`, no `..`). VM must be Running (copy rides SSH). Refuses to
overwrite an existing host path without `--force`. The shared mount
is read-only, so pull is the only way results leave a clone.

## destroy NAME

Fixed order, each step aborting the rest on failure:

1. Gates: exactly one NAME; `--pull GUEST=HOST` (repeatable, `--keep`
   is an alias) **or** explicit `--no-pull` — silently discarding
   results is refused. `nine-lima-base` marker in
   `~/.lima/NAME/` refuses (SECURITY_REFUSED) without `--allow-base`.
   Confirm gate: `--confirm-name NAME` / `--yes` / `--force`, else an
   interactive type-the-name prompt; non-interactive without a bypass
   is refused.
2. Pull every `--pull` path to the host.
3. `tailscale logout` in the guest (no dead node left on the
   tailnet; free-plan device cap). Logout failure aborts destroy
   unless `--keep-tailscale` was explicit. A Stopped VM cannot log
   out, so destroy refuses up front without `--keep-tailscale`.
   "Not logged in" counts as already clear.
4. `limactl stop` if Running, then `limactl delete --tty=false NAME`;
   the shared clone marker is cleaned up.

Known bypass, out of this card's scope: `delete`/`remove`/`rm` in
`bin/lima-cli` still thin-forward to `limactl delete`; narrowing them
into this gate is NIN-783 batch 2 (contract note). Until then agents
must use `destroy`.

## Threat model

- **Kept secrets are the trust boundary.** A clone is a full copy of
  the source's credentials and context. Anyone who can clone can
  impersonate the source's gh/linear/OpenCode identity; treat clone
  creation and the clone's disk as credential-equivalent. Destroy
  promptly; do not clone a VM into a less-trusted context.
- **Marker forgery.** The shared clone-source marker is host-written
  on a guest-read-only mount; a guest cannot forge its own marker.
  Another host process with write access to `~/lima-shared` could —
  that is already host-level trust. The param alone opens nothing;
  the marker alone opens nothing; consumed state prevents replay.
- **Key channel.** Key never in argv/log/envelope/evidence; stdin to
  guest, `/run` temp file overwritten+deleted by the helper trap;
  host key file must be 0600. Stub tests assert the key is absent
  from argv logs and stdout.
- **Dead nodes / disk.** Logout-before-delete and pull-before-delete
  are ordered and abort-on-failure; `--keep-tailscale`/`--no-pull`
  are explicit, auditable opt-outs in the envelope.
- **Base protection** is a marker check, not a lock: host users can
  remove the marker. It guards against agent/operator mistakes, not
  host compromise.

## Verification

Stub/fixture (this environment, no limactl): Rust black-box tests
with a stateful stub `limactl` (preflight branches, stop-before-clone,
marker write, reauth argv/stdin hygiene, pull overwrite guard,
destroy gates + pull/logout/delete ordering, logout-failure abort,
dry-run no-mutation) and template gate tests
(`tests/test_clone_reauth_template.py`). YAML parses; extracted guest
scripts pass `bash -n`.

Mac checklist (not done, do not claim): real `limactl clone` CoW
timing + `du` divergence curve; clone boot with `--fast-start`
(NIN-781) timing; `PARAM_NINE_CLONE_REAUTH` actually reaching Stage
C; tailscale status transitions + tailnet node count before/after
reauth and destroy; general finalized VM reauth still exit 1; key
handoff channel under revoked sudo (above); `tailscale logout` as
guest user during destroy; template drift after deploy
(`build-and-deploy.sh` + `check-drift`).
