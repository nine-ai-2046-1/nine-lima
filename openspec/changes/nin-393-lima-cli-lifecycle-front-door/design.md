# Design: nin-393-lima-cli-lifecycle-front-door

Status: option 1 selected (Raymond, 指揮塔 widget, 2026-12-05 15:11
Asia/Shanghai). The decision below is the contract that was applied.
Option 2 was not selected.

## Context

Raymond's 15:10 clarification points the front door at `lima-cli`, not
at PATH `lima`. Official lima stays a shell into `default`. lima-cli
today has no bare `start` / `stop` / `shell` / `list`.

Hard rules from 指揮塔 after that clarification (and matching his
words): official lima completely untouched under the default option;
do not cover existing lima-cli subcommands; `lima-cli start` ≠
`start-vm`; delete requires an explicit name, no auto `-y`, no CWD
default.

## Decision

### 1. Default: lima-cli is the front door (option 1)

In `bin/lima-cli`, after the reserved commands are handled, dispatch
known limactl lifecycle verbs with `exec limactl "$cmd" "$@"`.

Reserved (never forwarded, existing behavior unchanged):

```
setup | create-vm | start-vm | verify-vm | check-drift | proxy | version | help
```

First-class thin verbs (Raymond named these):

```
start | stop | shell | list
```

Also thin-forward, because today's limactl 2.3.0 help already documents
them and they do not collide:

```
restart | delete | remove | rm
```

Any further limactl subcommand may be added the same way only if
`limactl --help` lists it and the name is not reserved. Do not invent
the rest of the list in code before checking that help text.

```
cmd="${1:-help}"
# reserved commands: existing lima-cli paths (setup, create-vm, …)
# thin verbs:
case "$cmd" in
  start|stop|shell|list|restart|delete|remove|rm)
    if { delete|remove|rm; } and no INSTANCE in "$@"; then
      usage; exit 1   # do not call limactl
    fi
    shift
    exec limactl "$cmd" "$@"
    ;;
esac
```

(`delete` / `remove` / `rm` are one command with aliases in limactl.)

### 2. Official lima is not touched (option 1)

- Do not replace `~/.local/bin/lima`.
- Do not overwrite or delete `~/.local/lima-*/bin/lima`.
- Do not install a PATH `lima` wrapper unless Raymond picks option 2.

After this change, `lima stop` will still fail the old way (shell into
`default`). Everyday short commands become `lima-cli stop vm-1`, etc.
Help and the usage guide must say that clearly.

### 3. `lima-cli start` ≠ `lima-cli start-vm`

| Command | Meaning |
|---------|---------|
| `lima-cli start NAME` | Thin `limactl start NAME` only |
| `lima-cli start-vm NAME [--proxy PORT]` | limactl start **plus** marker → ensure → converge → sync-env (NIN-291) |

`lima-cli start` MUST NOT call `start-vm.sh`. `start-vm` stays.

### 4. No CWD default on destroy (or on these thin verbs)

lima-cli's `default_vm_name()` (folder name) is for `create-vm` /
`verify-vm` / `start-vm`. It MUST NOT be applied to
`start|stop|shell|list|restart|remove|rm|delete`. Missing instance
on `remove` / `rm` / `delete` → usage, exit ≠ 0, no limactl call.
Do not inject `-y` / `--tty=false`.

### 5. Onboard setup ships the front door

`lima-cli setup` and `build-and-deploy.sh` install the updated
`lima-cli` to `~/.local/bin/lima-cli`. After a normal onboard, the
user can run `lima-cli stop vm-1` without a second install step.
Setup success text and `lima-cli help` list the new forms and remind
that `start` is not `start-vm`.

### 6. Option 2 (only if the card chooses it)

Layer the earlier PATH-`lima` wrapper on top of option 1: intercept
the same verbs on `~/.local/bin/lima`, `exec` official lima for
everything else, never overwrite `~/.local/lima-*/bin/lima`. Not in
scope unless Raymond picks option 2 in his own words.

## Alternatives rejected (for the default)

- **Change PATH `lima` as the only / default fix** — rejected for now:
  Raymond did not agree, and then asked for `lima-cli …` plus setup.
- **Make `lima-cli start` call `start-vm`** — rejected: two contracts.
- **CWD default for `lima-cli remove`** — rejected: can wipe `vm-1`.
- **Forward reserved names (`setup`, `help`, …) to limactl** —
  rejected: would break onboard and docs.

## Proof plan

See `tasks.md`. Never delete `vm-1`. `remove` / `delete` proofs use
help, an absent name, a dry check, or a disposable instance. Prefer a
disposable VM for live stop/start/restart/shell. If those are
live-tested on `vm-1`, restore it to Running afterwards. Official
`lima` path and checksum stay unchanged under option 1.

Implement-time note (2026-12-05): this environment has no live Lima VM.
Proof uses `tests/lima-cli-lifecycle.sh` with a stub `limactl` and a
temp `HOME`. `vm-1` is never passed to delete. limactl 2.3.0 tag
`cmd/limactl/main.go` registers `start`, `stop`, `shell`, `list`,
`restart`, and `delete`; `delete.go` aliases are `remove` and `rm`.
`list.go` also aliases `ls`. `ls` and every other limactl subcommand
were left unforwarded because they are outside the agreed verb list.
