#!/usr/bin/env bash
# NIN-393: lima-cli thin limactl front door.
#
# Uses a stub limactl and a temp HOME. Does not start a VM, does not call a
# real delete, and does not name vm-1.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$ROOT/bin/lima-cli"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }

[ -f "$CLI" ] || fail "missing $CLI"

HOME_DIR="$WORK/home"
BIN="$HOME_DIR/.local/bin"
LOG="$WORK/limactl.log"
HITS="$WORK/hits.log"
mkdir -p "$BIN" "$WORK/cwd-not-default" "$WORK/vm-1"
: > "$LOG"
: > "$HITS"

export HOME="$HOME_DIR"
export NIN393_LOG="$LOG"
export NIN393_HITS="$HITS"
export PATH="$BIN:/usr/bin:/bin"
unset LIMA_CLI_HOME

cat > "$BIN/limactl" << 'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$NIN393_LOG"
if [ "${1:-}" = "--version" ]; then
  echo "limactl version 2.3.0-stub"
  exit 0
fi
case "${1:-}" in
  list)
    echo "NAME    STATUS"
    echo "stub-empty    Stopped"
    exit 0
    ;;
  start|stop|shell|restart|delete|remove|rm)
    printf 'FATA[0000] instance "%s" does not exist\n' "${2:-}" >&2
    exit 1
    ;;
esac
printf 'stub-limactl: unhandled: %s\n' "$*" >&2
exit 2
EOF
chmod 755 "$BIN/limactl"

clear_log() { : > "$LOG"; : > "$HITS"; }

assert_log_exact() {
  local want="$1"
  local got
  got="$(cat "$LOG")"
  [ "$got" = "$want" ] || fail "limactl log want $(printf '%q' "$want") got $(printf '%q' "$got")"
}

assert_log_empty() {
  [ ! -s "$LOG" ] || fail "limactl was called: $(cat "$LOG")"
}

# --- static ---
bash -n "$CLI"
bash -n "$ROOT/scripts/build-and-deploy.sh"
bash -n "$ROOT/install.sh"
bash -n "$ROOT/tests/lima-cli-lifecycle.sh"
pass "bash -n on changed scripts"

for f in bin/lima-cli scripts/build-and-deploy.sh install.sh; do
  if grep -nE 'ln[[:space:]]+-sf[[:space:]].*bin/lima([^a-zA-Z.-]|$)' "$ROOT/$f"; then
    fail "$f links or replaces official lima"
  fi
done
git -C "$ROOT" diff --exit-code -- scripts/install-lima.sh \
  || fail "scripts/install-lima.sh must stay the official installer, unchanged"
pass "official lima installer and PATH lima are not replaced by this change"

for needle in \
  'exec bash "$CLI_HOME/scripts/create-vm.sh"' \
  'exec bash "$CLI_HOME/scripts/start-vm.sh"' \
  'exec bash "$CLI_HOME/scripts/verify-vm.sh"' \
  'exec bash "$CLI_HOME/scripts/check-template-drift.sh"' \
  'exec bash "$CLI_HOME/scripts/proxy.sh"' \
  'bash "$CLI_HOME/scripts/build-and-deploy.sh"' \
  'bash "$CLI_HOME/scripts/install-lima.sh"' \
  'exec limactl "$cmd" "$@"'
do
  grep -qF "$needle" "$CLI" || fail "dispatcher missing: $needle"
done
pass "reserved commands still name the same scripts"

# --- help / version ---
clear_log
ver="$("$CLI" version)"
printf '%s\n' "$ver" | head -n 1 | grep -qx 'lima-cli 1.0.0' || fail "version changed: $ver"
assert_log_empty
pass "version stays lima-cli 1.0.0 and does not call limactl"

help="$("$CLI" help)"
for needle in \
  'lima-cli start [args...]' \
  'lima-cli stop|shell|list [args...]' \
  'lima-cli list' \
  'NOT start-vm' \
  'marker write' \
  'ensure' \
  'converge' \
  'lima stop 仍然唔會停 VM' \
  'lima-cli start-vm'
do
  printf '%s\n' "$help" | grep -qF "$needle" || fail "help missing: $needle"
done
assert_log_empty
pass "help documents thin verbs and start ≠ start-vm"

# --- reserved dispatch, real scripts where they are side-effect free ---
clear_log
"$CLI" start-vm --help > "$WORK/cli-start-vm-help.out"
bash "$ROOT/scripts/start-vm.sh" --help > "$WORK/direct-start-vm-help.out"
cmp -s "$WORK/cli-start-vm-help.out" "$WORK/direct-start-vm-help.out" \
  || fail "start-vm --help is not the start-vm.sh help"
grep -q 'provision' "$WORK/cli-start-vm-help.out" \
  || fail "start-vm --help lost its provision description"
assert_log_empty
pass "start-vm --help still dispatches to scripts/start-vm.sh"

clear_log
(
  cd "$WORK/cwd-not-default"
  "$CLI" create-vm --dry-run
) > "$WORK/dry.out"
grep -q 'vm name:  cwd-not-default' "$WORK/dry.out" || fail "create-vm dry-run lost folder default"
grep -q 'scripts/create-vm.sh' "$WORK/dry.out" || fail "create-vm dry-run lost create-vm.sh"
assert_log_empty
pass "create-vm --dry-run still targets create-vm.sh and does not call limactl"

clear_log
"$CLI" check-drift --help > "$WORK/cli-drift-help.out"
bash "$ROOT/scripts/check-template-drift.sh" --help > "$WORK/direct-drift-help.out"
cmp -s "$WORK/cli-drift-help.out" "$WORK/direct-drift-help.out" \
  || fail "check-drift --help is not check-template-drift.sh --help"
assert_log_empty
pass "check-drift --help still dispatches to check-template-drift.sh"

clear_log
set +e
"$CLI" proxy nosuch > "$WORK/proxy.out" 2> "$WORK/proxy.err"
proxy_rc=$?
set -e
[ "$proxy_rc" -ne 0 ] || fail "unknown proxy subcommand should fail"
grep -q '未知子指令' "$WORK/proxy.err" || fail "proxy unknown subcommand changed"
assert_log_empty
pass "proxy unknown subcommand stays lima-cli and does not call limactl"

# Fixture scripts prove the remaining reserved arms exec CLI_HOME scripts,
# and that thin start cannot reach start-vm.sh.
FIX="$WORK/fixture"
mkdir -p "$FIX/scripts" "$FIX/templates"
for s in create-vm.sh verify-vm.sh check-template-drift.sh proxy.sh build-and-deploy.sh install-lima.sh start-vm.sh; do
  cat > "$FIX/scripts/$s" << EOF
#!/bin/sh
printf 'hit %s %s\n' "$s" "\$*" >> "\$NIN393_HITS"
exit 42
EOF
  chmod 755 "$FIX/scripts/$s"
done

clear_log
set +e
LIMA_CLI_HOME="$FIX" "$CLI" start nin393-absent > "$WORK/thin-start.out" 2> "$WORK/thin-start.err"
thin_rc=$?
set -e
[ "$thin_rc" -eq 1 ] || fail "thin start exit $thin_rc, want stub exit 1"
[ ! -s "$HITS" ] || fail "lima-cli start reached a CLI_HOME script: $(cat "$HITS")"
assert_log_exact "start nin393-absent"
grep -q '未知指令' "$WORK/thin-start.err" && fail "thin start printed 未知指令"
pass "lima-cli start execs limactl start and cannot reach start-vm.sh"

clear_log
set +e
LIMA_CLI_HOME="$FIX" "$CLI" start-vm sentinel-name > "$WORK/svm.out" 2> "$WORK/svm.err"
svm_rc=$?
set -e
[ "$svm_rc" -eq 42 ] || fail "start-vm did not reach the fixture script (exit $svm_rc)"
grep -q 'hit start-vm.sh sentinel-name' "$HITS" || fail "start-vm args were not passed through: $(cat "$HITS")"
assert_log_empty
pass "lima-cli start-vm still execs scripts/start-vm.sh"

clear_log
set +e
LIMA_CLI_HOME="$FIX" "$CLI" verify-vm named-vm >/dev/null 2>&1
LIMA_CLI_HOME="$FIX" "$CLI" create-vm named-vm >/dev/null 2>&1
LIMA_CLI_HOME="$FIX" "$CLI" proxy status named-vm >/dev/null 2>&1
set -e
grep -q 'hit verify-vm.sh named-vm' "$HITS" || fail "verify-vm dispatch: $(cat "$HITS")"
grep -q 'hit create-vm.sh named-vm' "$HITS" || fail "create-vm dispatch: $(cat "$HITS")"
grep -q 'hit proxy.sh status named-vm' "$HITS" || fail "proxy dispatch: $(cat "$HITS")"
assert_log_empty
pass "verify-vm, create-vm, and proxy still exec their scripts"

# --- thin verbs match the stub limactl, including absent-name errors ---
unset LIMA_CLI_HOME
match_limactl() {
  local label="$1"
  shift
  clear_log
  set +e
  limactl "$@" > "$WORK/direct.out" 2> "$WORK/direct.err"
  direct_rc=$?
  "$CLI" "$@" > "$WORK/cli.out" 2> "$WORK/cli.err"
  cli_rc=$?
  set -e
  [ "$direct_rc" -eq "$cli_rc" ] || fail "$label exit limactl=$direct_rc lima-cli=$cli_rc"
  cmp -s "$WORK/direct.out" "$WORK/cli.out" || fail "$label stdout differs"
  cmp -s "$WORK/direct.err" "$WORK/cli.err" || fail "$label stderr differs"
  grep -q '未知指令' "$WORK/cli.err" && fail "$label printed 未知指令"
  printf '%s\n' "$WORK/cli.err" | grep -q . || true
  pass "$label matches limactl (exit $cli_rc)"
}

match_limactl "stop absent" stop nin393-absent
grep -q 'does not exist' "$WORK/cli.err" || fail "stop absent was not a limactl-class error"
match_limactl "start absent" start nin393-absent
grep -q 'does not exist' "$WORK/cli.err" || fail "start absent was not a limactl-class error"
match_limactl "list" list
grep -q 'NAME    STATUS' "$WORK/cli.out" || fail "list did not forward limactl list output"
match_limactl "shell absent" shell nin393-absent
match_limactl "restart absent" restart nin393-absent

# No folder-name default on thin verbs.
clear_log
(
  cd "$WORK/cwd-not-default"
  set +e
  "$CLI" stop
  "$CLI" start
  set -e
) >/dev/null 2>&1 || true
assert_log_exact "$(printf '%s\n' stop start)"
pass "stop/start do not substitute the folder name"

# --- remove safety ---
refuse_destroy() {
  local label="$1"
  shift
  clear_log
  set +e
  (
    cd "$WORK/vm-1"
    "$CLI" "$@"
  ) > "$WORK/refuse.out" 2> "$WORK/refuse.err"
  rc=$?
  set -e
  [ "$rc" -ne 0 ] || fail "$label exited 0"
  assert_log_empty
  grep -q '未知指令' "$WORK/refuse.err" && fail "$label printed 未知指令"
  grep -q '需要明確嘅 INSTANCE 名' "$WORK/refuse.err" || fail "$label missing instance error"
  grep -q 'vm-1' "$WORK/refuse.err" && fail "$label leaked the folder name vm-1 into usage"
  ! grep -q 'vm-1' "$LOG" || fail "$label called limactl with vm-1"
  pass "$label exits non-zero and does not call limactl"
}

refuse_destroy "remove with no args" remove
refuse_destroy "rm with no args" rm
refuse_destroy "delete with no args" delete
refuse_destroy "remove -y only" remove -y
refuse_destroy "delete --tty=false only" delete --tty=false
refuse_destroy "remove empty name" remove ""

clear_log
set +e
"$CLI" delete -y nin393-absent > "$WORK/del.out" 2> "$WORK/del.err"
del_rc=$?
set -e
[ "$del_rc" -eq 1 ] || fail "forwarded delete exit $del_rc"
assert_log_exact "delete -y nin393-absent"
grep -q -- '--tty=false' "$LOG" && fail "lima-cli injected --tty=false"
pass "explicit delete forwards user flags and does not add --tty=false"

# Unknown / invented verb is still rejected.
clear_log
set +e
"$CLI" not-a-verb > "$WORK/unk.out" 2> "$WORK/unk.err"
unk_rc=$?
set -e
[ "$unk_rc" -eq 1 ] || fail "unknown verb exit $unk_rc"
grep -q '未知指令' "$WORK/unk.err" || fail "unknown verb should say 未知指令"
assert_log_empty
pass "invented verb is still 未知指令"

# --- onboard setup ships the dispatcher and does not write official lima ---
clear_log
"$CLI" setup > "$WORK/setup.out" 2> "$WORK/setup.err"
[ -x "$BIN/lima-cli" ] || fail "setup did not install ~/.local/bin/lima-cli"
[ ! -e "$BIN/lima" ] || fail "setup replaced ~/.local/bin/lima"
if compgen -G "$HOME_DIR/.local/lima-*" > /dev/null; then
  fail "setup wrote ~/.local/lima-*"
fi
grep -q 'lima-cli start|stop|shell' "$WORK/setup.out" || fail "setup success text missing thin verbs"
grep -q '≠ start-vm' "$WORK/setup.out" || fail "setup success text missing start ≠ start-vm"
grep -q 'lima stop 仍然唔會停 VM' "$WORK/setup.out" || fail "setup success text missing official lima note"
installed_help="$("$BIN/lima-cli" help)"
printf '%s\n' "$installed_help" | grep -qF 'lima-cli stop|shell|list' \
  || fail "installed lima-cli help missing thin verbs"
clear_log
set +e
"$BIN/lima-cli" stop nin393-absent > "$WORK/inst.out" 2> "$WORK/inst.err"
inst_rc=$?
set -e
[ "$inst_rc" -eq 1 ] || fail "installed lima-cli stop exit $inst_rc"
assert_log_exact "stop nin393-absent"
grep -q 'does not exist' "$WORK/inst.err" || fail "installed stop was not a limactl-class error"
grep -q '未知指令' "$WORK/inst.err" && fail "installed stop printed 未知指令"
pass "setup installs the dispatcher and leaves official lima untouched"

pass "NIN-393 lima-cli lifecycle front door"
