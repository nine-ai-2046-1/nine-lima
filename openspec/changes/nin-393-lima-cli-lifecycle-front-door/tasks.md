# Tasks: nin-393-lima-cli-lifecycle-front-door

Status: **option 1 applied.** Raymond's 指揮塔 widget (2026-12-05 15:11
Asia/Shanghai) answered「只改 lima-cli，官方 lima 唔郁」. Option 2 was
not selected. Do not merge. Do not comment on Linear.

Branch: `photovideo2046/nin-393-enhancement-lima-stop-shell-remove`
Base: `main` @ `91b10ad`.

## 0. Contract gate

- [x] 0.1 Raymond picks, in his own words, in 指揮塔's chat:
  (1) lima-cli only, official lima untouched; or
  (2) lima and lima-cli both as front doors; or
  (3) not now.
  A call brief or an agent saying he agreed is not enough.
  If (3), stop. If (1), implement this document. If (2), implement
  this document plus the PATH-`lima` wrapper already described as
  option 2. No code, no PR, no Linear comment, no vm-1 lifecycle
  ops before that pick.
  - Picked (1). Widget text: 「只改 lima-cli，官方 lima 唔郁」.

## 1. lima-cli dispatcher

- [x] 1.1 In `bin/lima-cli`, add thin `exec limactl <verb>` for
  `start|stop|shell|list|restart|delete|remove|rm`. Keep reserved
  commands unchanged: `setup`, `create-vm`, `start-vm`, `verify-vm`,
  `check-drift`, `proxy`, `version`, `help`.
- [x] 1.2 `remove|rm|delete` with zero INSTANCE args → usage, exit ≠ 0,
  no limactl call. Never inject `-y` / `--tty=false`. Never use
  `default_vm_name()` for these thin verbs.
- [x] 1.3 `lima-cli start` must not call `start-vm.sh` (grep / review).
  - The `start` arm is `exec limactl "$cmd" "$@"`. A fixture
    `start-vm.sh` is not hit. `start-vm` still execs that script.
- [x] 1.4 Any extra limactl verb is added only after checking
  `limactl --help`, and only if the name is not reserved.
  - Checked lima v2.3.0 `cmd/limactl/main.go` and `delete.go`.
    Agreed verbs are registered there; delete aliases are `remove`
    and `rm`. No further verb was added. `ls` (alias of `list`) stays
    unforwarded.

## 2. Onboard setup and docs

- [x] 2.1 `lima-cli setup` / `build-and-deploy.sh` install the updated
  dispatcher to `~/.local/bin/lima-cli` as part of normal onboard.
  - Existing `put` of `bin/lima-cli` is the install path. Temp-HOME
    `lima-cli setup` installs it. `install.sh` still ends in `lima-cli setup`.
- [x] 2.2 `lima-cli help` + setup success text: document
  `lima-cli start|stop|shell|list|…`, and **`lima-cli start` ≠
  `lima-cli start-vm`**. Under option 1, also say official `lima`
  is unchanged (`lima stop` is still not a stop).
- [x] 2.3 (Option 2 only, if chosen) PATH `lima` wrapper as in the
  previous draft: verbs → limactl, everything else execs official
  lima, never overwrite `~/.local/lima-*/bin/lima`.
  - Not chosen. No PATH `lima` wrapper. `scripts/install-lima.sh` is
    unchanged and remains the only official `lima` symlink.

## 3. Prove units (never destroy vm-1)

- [x] 3.1 Static: `bash -n`; reserved commands still dispatch to the
  same scripts; official `lima` path/checksum unchanged under option 1.
  - `bash tests/lima-cli-lifecycle.sh`. No live `~/.local/bin/lima` on
    this host; the temp-HOME setup creates neither `~/.local/bin/lima`
    nor `~/.local/lima-*`.
- [x] 3.2 Dispatch: `lima-cli stop nin393-absent` / `start nin393-absent`
  / `lima-cli list` match the same class of result or error as the
  corresponding `limactl` command, not `未知指令`. Notify before
  limactl use; help-only where enough.
  - Stub `limactl`. stdout, stderr, and exit code match. Absent-name
    stderr is `instance "…" does not exist`, exit 1.
- [x] 3.3 Reserved: `lima-cli start-vm --help` still describes
  marker/ensure/converge; `lima-cli help` / `setup` / `version` unchanged
  in role.
  - `start-vm --help` matches `scripts/start-vm.sh --help` (provision
    text). `lima-cli help` still documents marker → ensure → converge
    on `start-vm`, and states that thin `start` is not that path.
    `version` remains `lima-cli 1.0.0`.
- [x] 3.4 Boundary: `lima-cli start` argv path cannot reach
  `start-vm.sh`.
- [x] 3.5 Remove safety: `lima-cli remove` with no args exits ≠ 0 and
  does not call delete; no CWD default. Never `lima-cli remove vm-1`
  / `delete vm-1`.
  - Also `rm`, `delete`, `remove -y`, `delete --tty=false`, and an
    empty name. A cwd named `vm-1` is not forwarded. An explicit
    absent name is forwarded without adding `--tty=false`.
- [x] 3.6 Live prove (only after agreement): prefer a disposable
  instance. Never delete `vm-1`. If stop/start/restart are live-tested
  on `vm-1`, restore Running and record `limactl list` before and after.
  - No live Lima VM in this environment. Proof is the stub script
    above. `vm-1` is never passed to delete.

## 4. PR (after proves)

- [x] 4.1 Open PR from the agreed branch; do not merge; do not comment
  on Linear unless the human asks. Send the PR link and short usage
  back to 指揮塔 for the chat.
  - PR opened from this branch against `main` @ `91b10ad`. Not merged.
    No Linear comment.
