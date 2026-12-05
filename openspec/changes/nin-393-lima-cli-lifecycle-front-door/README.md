# OpenSpec: NIN-393 lima-cli lifecycle front door

**Status:** agreed 2026-12-05 15:11 Asia/Shanghai. Raymond's widget in
指揮塔's chat answered「只改 lima-cli，官方 lima 唔郁」(option 1).
Applied on branch `photovideo2046/nin-393-enhancement-lima-stop-shell-remove`.
PR opened; not merged. Official lima stays untouched.

**Default contract (matches Raymond's 15:10 clarification):**
add a front door on `lima-cli` for `start` / `stop` / `shell` / `list`
and other `limactl` commands that do not collide with existing lima-cli
subcommands. Wire it in onboard `lima-cli setup`. Leave official `lima`
completely untouched.

The earlier PATH-`lima` wrapper is **not** the default. It is only
option 2 on 指揮塔's card, if Raymond explicitly picks it.

- Linear: https://linear.app/nineai/issue/NIN-393/enhancement-lima-stop-shell-remove-start-應對齊-limactl不必直接用-limactl
- Branch: `photovideo2046/nin-393-enhancement-lima-stop-shell-remove`
- Base: `91b10ad`

Files: `.openspec.yaml`, `proposal.md`, `design.md`, `tasks.md`,
`specs/workflow/lima-lifecycle/spec.md`.
