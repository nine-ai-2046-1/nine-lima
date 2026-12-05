# Proposal: nin-393-lima-cli-lifecycle-front-door

Status: option 1 selected by Raymond (指揮塔 widget, 2026-12-05 15:11
Asia/Shanghai) and applied in this change. Official lima stays untouched.

## Why

Raymond clarified in 指揮塔's chat at 15:10 Asia/Shanghai (his own
words): he wants `lima-cli start`, `stop`, `shell`, `list`, and other
commands that `limactl` can already do, exposed through a front door,
and that front door must be set up for the user during onboard setup.
He also asked what `bin/lima` is today.

He did **not** agree to the earlier OpenSpec that changes PATH `lima`.

Facts already verified (2026-12-05, read-only, no lifecycle ops on
`vm-1`):

1. **`~/.local/bin/lima` is official Lima 2.3.0**, a symlink to
   `~/.local/lima-2.3.0/bin/lima`. It is only an alias for
   `limactl shell $LIMA_INSTANCE` (default instance name `default`).
   It is not a limactl front door. `lima stop` does not stop a VM.

2. **Installed lima-cli 1.0.0** (main tip `91b10ad`) dispatches:
   `setup`, `create-vm`, `start-vm`, `verify-vm`, `check-drift`,
   `proxy`, `version`, `help`. `lima-cli stop` / `shell` / `start` /
   `list` each print `未知指令` and exit 1.

3. **The real short forms already exist under limactl 2.3.0:**
   `limactl stop INSTANCE`, `limactl start NAME`, `limactl shell INSTANCE`,
   `limactl list`, `limactl restart INSTANCE`, `limactl delete INSTANCE`
   (aliases `remove`, `rm`).

4. **`lima-cli start-vm` is not a raw start.** It also runs nine-lima
   start steps (marker → ensure → converge → sync-env, NIN-291).
   A new `lima-cli start` MUST stay a thin `limactl start` and MUST NOT
   become `start-vm`.

## What Changes (default: option 1)

- Extend `lima-cli` so that, after onboard `setup` / install, the user
  can run:
  - `lima-cli start|stop|shell|list …` as thin `exec limactl <verb> …`
  - plus other **non-colliding** limactl verbs the same way
    (verified at implement time from `limactl --help`; already known
    from today's help: `restart`, `delete` / `remove` / `rm`)
- **Reserved lima-cli subcommands stay lima-cli's**, never forwarded
  to limactl: `setup`, `create-vm`, `start-vm`, `verify-vm`,
  `check-drift`, `proxy`, `version`, `help`.
- **`lima-cli start` ≠ `lima-cli start-vm`.** Help must say so.
- **Remove safety:** `lima-cli remove` / `rm` / `delete` require an
  explicit INSTANCE name; no CWD-folder default; no auto `-y` /
  `--tty=false`.
- **Official `lima` is left completely alone:** do not replace
  `~/.local/bin/lima`, and do not overwrite `~/.local/lima-*/bin/lima`.
- Onboard `lima-cli setup` (and `build-and-deploy.sh` / install) MUST
  deploy this dispatcher so a new user gets the short commands without
  a second manual step. Help / guides must show the new forms.

### Option 2 (only if Raymond picks it on the card)

Keep everything in option 1, **and** also install a PATH `lima`
wrapper that intercepts the same lifecycle verbs and execs official
lima for everything else, without overwriting the official binary.
Do not implement option 2 unless he explicitly chooses it.

## Capabilities

### New Capabilities

- `workflow/lima-lifecycle`: `lima-cli` front door for `start` / `stop`
  / `shell` / `list` and other non-colliding limactl verbs; official
  lima untouched; `lima-cli start` distinct from `start-vm`; destructive
  verbs require an explicit instance name; onboard setup ships it.

### Modified Capabilities

- `lima-cli help` / setup docs gain the short forms. NIN-291
  `start-vm` behavior is unchanged.

## Impact

- Code changes likely in `bin/lima-cli` (dispatch + usage), setup /
  install scripts, and docs. Official lima binary and PATH `lima`
  unchanged under option 1. `scripts/start-vm.sh` behavior unchanged.
- Option 1 was selected. This change applies it and opens a PR. Merging,
  commenting on Linear, and operating on `vm-1` stay out of scope.

## Evidence already on hand (2026-12-05 Asia/Shanghai)

- Raymond's clarification (指揮塔 chat, 15:10): wants `lima-cli start`,
  `stop`, `shell`, `list` and other limactl commands as a front door,
  installed during onboard setup; asked what `bin/lima` is.
- Mac probes and box summary under
  `/workspace/nin-393-evidence/paused-entrypoint-evidence-20261205-1504-asia-shanghai.md`
- GitHub / installed lima-cli at `91b10ad` confirm the reserved
  subcommand list above.
