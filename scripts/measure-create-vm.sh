#!/usr/bin/env bash
# ====================================================================
# NIN-780 F1a: repeatable create-vm timing measurement protocol.
#
#   3 cold runs + 3 warm runs, each a brand-new VM named
#   nin780-measure-<cold|warm>-<n>-<timestamp>-<pid>, created through
#   scripts/create-vm.sh --timing-json. Prints per-stage median and
#   distribution (min/median/max + every sample) from the timing JSON.
#
# Safety contract:
#   * Never touches an existing VM: generated names only, collision aborts.
#   * Prints each VM name + purpose and waits for human confirmation
#     before creating it (--yes skips the prompt, nothing else).
#   * "Cold" only clears the Lima image download cache when
#     --clear-image-cache is given explicitly (and confirmed, unless
#     --yes). Without the flag cold runs still happen but the cache is
#     left alone and the report says so.
#   * Measured VMs are KEPT by default; deletion happens only with the
#     explicit --cleanup flag, and only for names this run created.
#   * No numbers are baked in: every figure comes from a timing JSON
#     produced by the run itself.
#   * Boot baselines (owner direction): after the create samples, the
#     last VM this run created is stop/start cycled --runs times via
#     the default full-converge path (lima-cli start-vm), and --runs
#     times via --fast-start IF that flag is supported (probed from
#     help output; NIN-781 not landed yet, so normally reported
#     unavailable/not-yet-implemented with no numbers). This script
#     never implements --fast-start and never changes default boot.
#   * Health signal: guest `nine-lima-health --json` (NIN-783) is
#     consumed read-only after each create and each boot. If absent
#     it is reported unavailable (NIN-783); that never fails the
#     measurement and no log-eyeballing substitutes for it. No health
#     prototype is installed by this card.
#   * Owner v2 ephemeral baselines (main table): A = full create
#     start -> health ok=true; B = clone-vm + --fast-start start ->
#     health ok=true; C = clone-vm + full converge start -> health
#     ok=true. clone-vm (S3), --fast-start (NIN-781) and
#     nine-lima-health (NIN-783) are not landed yet: unsupported
#     pieces are probed from help output and reported unavailable
#     with no numbers, never implemented here. Cold/warm create
#     distribution and the two boot baselines stay as auxiliary
#     diagnostics; A/B/C is the headline.
#   * Boot diagnose segment (default on, --no-boot-diagnose skips):
#     stop/start the measure VM via plain limactl and poll read-only
#     guest evidence (/run/lima-boot-done, cloud-final journal,
#     cloud-init.log, instance-id) into a timeline. It collects
#     evidence only; the conclusion field is left for measured data.
# ====================================================================
set -uo pipefail

usage() {
  cat <<'EOF'
用法: ./scripts/measure-create-vm.sh [選項]
  --profile PROFILE    minimal|standard|full（預設 standard）
  --runs N             cold 同 warm 各跑幾多次（預設 3）
  --out DIR            timing JSON 輸出目錄（預設 ./nin780-measure-<timestamp>）
  --clear-image-cache  cold run 前清 Lima image download cache
                       （explicit 先清；冇呢個 flag 絕對唔刪 cache）
  --cleanup            量完刪除今次建嘅 VM（預設保留，印名俾人手清）
  --yes                跳過 human confirm prompt（唔跳過任何安全檢查）
  --dry-run-plan       只印計劃（VM 名/步驟），唔需要 limactl，唔建 VM
  --health-timeout N   health ok=true poll timeout 秒（預設 600）
  --health-poll-interval N
                       health poll 間隔秒（預設 5，可小數）
  --diagnose-timeout N boot 診斷 poll timeout 秒（預設 600）
  --no-boot-diagnose   跳過 boot 診斷段（預設開）
  主表三條 ephemeral baseline（落指令 → health ok=true，幾秒）：
  A full create；B clone + --fast-start（S3/NIN-781，未支援明寫
  unavailable 唔填數）；C clone + full converge（S3 clone 未支援
  明寫 unavailable）。輔助：cold/warm create 分佈 + 兩個 boot
  baseline（full converge / --fast-start）保留做診斷對照。
  健康訊號 guest nine-lima-health --json（NIN-783，未落地明寫
  unavailable、終點未達 health ok 定義，唔扮、唔 fail 量測）
EOF
  exit "${1:-1}"
}

PROFILE="standard"
RUNS=3
OUT_DIR=""
CLEAR_CACHE=0
CLEANUP=0
ASSUME_YES=0
DRY_PLAN=0
HEALTH_TIMEOUT=600
HEALTH_POLL_INTERVAL=5
DIAGNOSE_TIMEOUT=600
BOOT_DIAGNOSE=1
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage 0 ;;
    --profile)
      [ $# -ge 2 ] || { echo "ERROR: --profile requires minimal|standard|full" >&2; exit 1; }
      PROFILE="$2"; shift 2 ;;
    --profile=*) PROFILE="${1#*=}"; shift ;;
    --runs)
      [ $# -ge 2 ] || { echo "ERROR: --runs requires a positive integer" >&2; exit 1; }
      RUNS="$2"; shift 2 ;;
    --runs=*) RUNS="${1#*=}"; shift ;;
    --out)
      [ $# -ge 2 ] || { echo "ERROR: --out requires a directory" >&2; exit 1; }
      OUT_DIR="$2"; shift 2 ;;
    --out=*) OUT_DIR="${1#*=}"; shift ;;
    --clear-image-cache) CLEAR_CACHE=1; shift ;;
    --cleanup) CLEANUP=1; shift ;;
    --yes) ASSUME_YES=1; shift ;;
    --dry-run-plan) DRY_PLAN=1; shift ;;
    --health-timeout)
      [ $# -ge 2 ] || { echo "ERROR: --health-timeout requires seconds" >&2; exit 1; }
      HEALTH_TIMEOUT="$2"; shift 2 ;;
    --health-timeout=*) HEALTH_TIMEOUT="${1#*=}"; shift ;;
    --health-poll-interval)
      [ $# -ge 2 ] || { echo "ERROR: --health-poll-interval requires seconds" >&2; exit 1; }
      HEALTH_POLL_INTERVAL="$2"; shift 2 ;;
    --health-poll-interval=*) HEALTH_POLL_INTERVAL="${1#*=}"; shift ;;
    --diagnose-timeout)
      [ $# -ge 2 ] || { echo "ERROR: --diagnose-timeout requires seconds" >&2; exit 1; }
      DIAGNOSE_TIMEOUT="$2"; shift 2 ;;
    --diagnose-timeout=*) DIAGNOSE_TIMEOUT="${1#*=}"; shift ;;
    --no-boot-diagnose) BOOT_DIAGNOSE=0; shift ;;
    *) echo "ERROR: unknown option: $1" >&2; usage 1 ;;
  esac
done

case "$PROFILE" in
  minimal|standard|full) ;;
  *) echo "ERROR: invalid --profile '$PROFILE' (expected minimal|standard|full)" >&2; exit 1 ;;
esac
case "$RUNS" in
  ''|*[!0-9]*|0) echo "ERROR: invalid --runs '$RUNS' (positive integer)" >&2; exit 1 ;;
esac
for _pair in "health-timeout:$HEALTH_TIMEOUT" "diagnose-timeout:$DIAGNOSE_TIMEOUT"; do
  case "${_pair#*:}" in
    ''|*[!0-9]*|0) echo "ERROR: invalid --${_pair%%:*} '${_pair#*:}' (positive integer seconds)" >&2; exit 1 ;;
  esac
done
case "$HEALTH_POLL_INTERVAL" in
  ''|*[!0-9.]*|.*|*.*.*) echo "ERROR: invalid --health-poll-interval '$HEALTH_POLL_INTERVAL' (seconds, may be fractional)" >&2; exit 1 ;;
esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAMP="$(date +%Y%m%d%H%M%S)"
[ -n "$OUT_DIR" ] || OUT_DIR="./nin780-measure-$STAMP"

vm_name() { printf 'nin780-measure-%s-%s-%s-%s' "$1" "$2" "$STAMP" "$$"; }

confirm() {
  # $1 = what is about to happen. --yes skips the prompt only.
  echo "==> $1"
  if [ "$ASSUME_YES" = 1 ]; then
    echo "    (--yes: confirmation skipped)"
    return 0
  fi
  printf '    Proceed? [y/N] '
  read -r answer || answer=""
  case "$answer" in
    y|Y|yes|YES) return 0 ;;
    *) echo "    aborted by operator"; return 1 ;;
  esac
}

# Lima image download cache locations (checked, printed, and only removed
# under --clear-image-cache). Absence is reported, never guessed around.
cache_candidates() {
  printf '%s\n' \
    "$HOME/Library/Caches/lima/download" \
    "$HOME/.cache/lima/download" \
    "${LIMA_HOME:-$HOME/.lima}/_cache/download"
}


LIMA_CLI="$SCRIPT_DIR/../bin/lima-cli"
now_epoch() { python3 -c 'import time; print(f"{time.time():.3f}")'; }

# Consume guest nine-lima-health --json (NIN-783) read-only. Never
# fails the measurement; absence is reported, not papered over.
health_probe() {
  local label="$1" vm="$2" dir="$OUT_DIR/health" rc ok_field
  mkdir -p "$dir"
  limactl shell "$vm" -- nine-lima-health --json >"$dir/$label.json" 2>"$dir/$label.stderr"
  rc=$?
  if [ "$rc" = 0 ] && [ -s "$dir/$label.json" ]; then
    echo "available" >"$dir/$label.status"
    ok_field="$(python3 - "$dir/$label.json" <<'PYEOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    print(d.get("ok", d.get("status", "(no ok/status field; schema not finalised)")))
except Exception:
    print("(unparseable; raw output saved, schema not finalised)")
PYEOF
)"
    echo "    health[$label]: nine-lima-health ok/status=$ok_field (raw: $dir/$label.json)"
  elif [ "$rc" = 127 ] || grep -qi 'not found\|no such file' "$dir/$label.stderr" 2>/dev/null; then
    echo "unavailable (NIN-783)" >"$dir/$label.status"
    rm -f "$dir/$label.json"
    echo "    health[$label]: unavailable (NIN-783) — nine-lima-health not in guest; measurement continues"
  else
    echo "error rc=$rc" >"$dir/$label.status"
    echo "    health[$label]: nine-lima-health exited $rc (raw stdout/stderr saved under $dir/); measurement continues"
  fi
  return 0
}

fast_start_supported() {
  # Capture-then-match: grep -q in a pipe would SIGPIPE the help
  # command and pipefail would misreport "unsupported".
  local help_text
  help_text="$(bash "$LIMA_CLI" help 2>/dev/null; bash "$SCRIPT_DIR/create-vm.sh" --help 2>/dev/null)"
  case "$help_text" in *--fast-start*) return 0 ;; *) return 1 ;; esac
}

clone_supported() {
  local help_text
  help_text="$(bash "$LIMA_CLI" help 2>/dev/null; bash "$SCRIPT_DIR/create-vm.sh" --help 2>/dev/null)"
  case "$help_text" in *clone-vm*) return 0 ;; *) return 1 ;; esac
}

# Poll guest nine-lima-health --json until ok=true.
# $1 label, $2 vm, $3 flow start epoch (command issued).
# Sets HEALTH_RESULT=ok|unavailable|timeout|error and, when ok,
# HEALTH_TOTAL seconds from $3 to first ok=true. Every poll's
# freshness_age is logged (or its absence noted). Absence of the
# health command is unavailable (NIN-783), never a fake endpoint.
HEALTH_RESULT="" HEALTH_TOTAL=""
health_poll() {
  local label="$1" vm="$2" t0="$3" dir="$OUT_DIR/health"
  local deadline attempt=0 rc parsed ok_val fresh now
  mkdir -p "$dir"
  : >"$dir/$label.polls.txt"
  HEALTH_RESULT="" HEALTH_TOTAL=""
  deadline="$(python3 -c "import time; print(f'{time.time() + $HEALTH_TIMEOUT:.3f}')")"
  while :; do
    attempt=$((attempt + 1))
    limactl shell "$vm" -- nine-lima-health --json >"$dir/$label.json" 2>"$dir/$label.stderr"
    rc=$?
    now="$(now_epoch)"
    if [ "$rc" = 127 ] || grep -qi 'not found\|no such file' "$dir/$label.stderr" 2>/dev/null; then
      HEALTH_RESULT="unavailable"
      echo "unavailable (NIN-783)" >"$dir/$label.status"
      rm -f "$dir/$label.json"
      echo "    health[$label]: unavailable (NIN-783) — endpoint health ok=true NOT reached; no substitute conclusion"
      return 0
    fi
    if [ "$rc" = 0 ] && [ -s "$dir/$label.json" ]; then
      parsed="$(python3 - "$dir/$label.json" <<'PYEOF'
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    ok = d.get("ok", d.get("status", "absent"))
    fresh = d.get("freshness_age", "absent")
    print(f"{ok} {fresh}")
except Exception:
    print("unparseable absent")
PYEOF
)"
      ok_val="${parsed%% *}" fresh="${parsed#* }"
      echo "epoch=$now attempt=$attempt ok=$ok_val freshness_age=$fresh" >>"$dir/$label.polls.txt"
      if [ "$ok_val" = "True" ] || [ "$ok_val" = "true" ]; then
        HEALTH_RESULT="ok"
        HEALTH_TOTAL="$(python3 -c "print(f'{$now-$t0:.3f}')")"
        echo "ok" >"$dir/$label.status"
        echo "    health[$label]: ok=true after ${HEALTH_TOTAL}s from flow start (attempt $attempt, freshness_age=$fresh, raw: $dir/$label.json)"
        return 0
      fi
    else
      echo "epoch=$now attempt=$attempt rc=$rc ok=error freshness_age=absent" >>"$dir/$label.polls.txt"
    fi
    if python3 -c "import sys, time; sys.exit(0 if time.time() >= $deadline else 1)"; then
      HEALTH_RESULT="timeout"
      echo "timeout after ${HEALTH_TIMEOUT}s (poll interval ${HEALTH_POLL_INTERVAL}s)" >"$dir/$label.status"
      echo "    health[$label]: no ok=true within ${HEALTH_TIMEOUT}s (poll every ${HEALTH_POLL_INTERVAL}s, $attempt attempts); endpoint NOT reached"
      return 0
    fi
    sleep "$HEALTH_POLL_INTERVAL"
  done
}

# Clone disk usage: actual (CoW-shared blocks counted once by du)
# vs apparent size, for the instance dir of a clone this run made.
# macOS du may lack --apparent-size; that limitation is reported.
clone_disk_usage() {
  local vm="$1" dir="${LIMA_HOME:-$HOME/.lima}/$1" actual apparent
  if [ ! -d "$dir" ]; then
    echo "disk: instance dir $dir not found — CoW usage not measured"
    return 0
  fi
  actual="$(du -sh "$dir" 2>/dev/null | awk '{print $1}')"
  apparent="$(du -sh --apparent-size "$dir" 2>/dev/null | awk '{print $1}')"
  [ -n "$apparent" ] || apparent="unavailable (du --apparent-size unsupported on this platform)"
  echo "disk: $dir actual(du -sh)=${actual:-unknown} apparent(du --apparent-size)=$apparent"
  echo "disk note: du actual counts shared CoW blocks once per file tree walk; it is an approximation of incremental clone cost, not a filesystem-level CoW accounting"
}

CLONE_NAMES=""
# Baseline B/C: clone from this run's VM, start, health ok=true.
# $1 label (b-fast-start|c-full-converge), $2 start flag ("" = default).
# Assumed clone interface when supported: lima-cli clone-vm <src> <dst>
# (S3 not landed; re-check this shape when it lands).
clone_baseline() {
  local label="$1" flag="$2" i clone t0 t1 clone_dur rc
  local samples="$OUT_DIR/baseline-$label.samples.txt"
  local clone_samples="$OUT_DIR/baseline-$label.clone-seconds.txt"
  : >"$samples"; : >"$clone_samples"
  i=1
  while [ "$i" -le "$RUNS" ]; do
    clone="nin780-measure-clone-${label%%-*}-$i-$STAMP-$$"
    if limactl list --format '{{.Name}}' 2>/dev/null | grep -qx "$clone"; then
      echo "ERROR: clone name collision: $clone already exists — aborting, existing VM untouched" >&2
      return 1
    fi
    confirm "clone VM '$BOOT_VM' -> '$clone' (purpose: NIN-780 baseline $label sample $i/$RUNS)" || return 1
    t0="$(now_epoch)"
    bash "$LIMA_CLI" clone-vm "$BOOT_VM" "$clone" >"$OUT_DIR/baseline-$label-$i.clone.log" 2>&1; rc=$?
    t1="$(now_epoch)"
    clone_dur="$(python3 -c "print(f'{$t1-$t0:.3f}')")"
    echo "$clone_dur" >>"$clone_samples"
    echo "    baseline[$label] cycle $i/$RUNS: clone ${clone_dur}s (rc=$rc)"
    [ "$rc" = 0 ] || { echo "ERROR: clone-vm failed rc=$rc (see baseline-$label-$i.clone.log)" >&2; return 1; }
    CLONE_NAMES="$CLONE_NAMES $clone"
    clone_disk_usage "$clone" | tee "$OUT_DIR/baseline-$label-$i.disk.txt"
    confirm "start clone '$clone' via lima-cli start-vm $flag (purpose: NIN-780 baseline $label sample $i/$RUNS)" || return 1
    if [ -n "$flag" ]; then
      bash "$LIMA_CLI" start-vm "$clone" "$flag" >"$OUT_DIR/baseline-$label-$i.start.log" 2>&1; rc=$?
    else
      bash "$LIMA_CLI" start-vm "$clone" >"$OUT_DIR/baseline-$label-$i.start.log" 2>&1; rc=$?
    fi
    [ "$rc" = 0 ] || { echo "ERROR: start-vm failed rc=$rc for clone $clone" >&2; return 1; }
    health_poll "baseline-$label-$i" "$clone" "$t0"
    if [ "$HEALTH_RESULT" = ok ]; then
      echo "$HEALTH_TOTAL" >>"$samples"
      echo "    baseline[$label] cycle $i/$RUNS: clone-start -> health ok=true ${HEALTH_TOTAL}s"
    else
      echo "    baseline[$label] cycle $i/$RUNS: health $HEALTH_RESULT — endpoint not reached, no total recorded"
    fi
    i=$((i + 1))
  done
  return 0
}

# Boot diagnose: evidence timeline only, conclusion left blank.
boot_diagnose() {
  local vm="$1" dir="$OUT_DIR/boot-diagnose" timeline
  local t_stop0 t_stop1 t_start start_pid rc_file poll_log
  local deadline attempt=0 shell_first="" bootdone_first="" guest_out
  mkdir -p "$dir"
  timeline="$dir/timeline.txt"
  : >"$timeline"
  echo "boot diagnose subject VM (created by this run): $vm" | tee -a "$timeline"
  confirm "stop VM '$vm' (purpose: NIN-780 boot diagnose timeline)" || return 1
  t_stop0="$(now_epoch)"
  limactl stop "$vm" >"$dir/stop.log" 2>&1 || {
    echo "ERROR: limactl stop failed for $vm (see $dir/stop.log)" >&2; return 1; }
  t_stop1="$(now_epoch)"
  echo "epoch=$t_stop0 event=stop_issued" >>"$timeline"
  echo "epoch=$t_stop1 event=stop_returned duration=$(python3 -c "print(f'{$t_stop1-$t_stop0:.3f}')")s" >>"$timeline"
  confirm "start VM '$vm' via plain limactl start (purpose: NIN-780 boot diagnose; observe provision, no converge wrapper)" || return 1
  rc_file="$dir/start.rc"
  t_start="$(now_epoch)"
  echo "epoch=$t_start event=start_issued (plain limactl start)" >>"$timeline"
  ( limactl start "$vm" >"$dir/start.log" 2>&1; echo $? >"$rc_file" ) &
  start_pid=$!
  deadline="$(python3 -c "import time; print(f'{time.time() + $DIAGNOSE_TIMEOUT:.3f}')")"
  while :; do
    attempt=$((attempt + 1))
    poll_log="$dir/poll-$attempt.log"
    guest_out="$(limactl shell "$vm" -- sh -c '
echo "instance_id=$(cat /var/lib/cloud/data/instance-id 2>/dev/null || cat /run/cloud-init/instance-id 2>/dev/null || echo absent)"
if [ -e /run/lima-boot-done ]; then
  echo "boot_done=present"
  stat -c "boot_done_mtime=%Y" /run/lima-boot-done 2>/dev/null || stat -f "boot_done_mtime=%m" /run/lima-boot-done 2>/dev/null || echo "boot_done_mtime=unknown"
else
  echo "boot_done=absent"
fi
echo "cloud_final_journal_begin"
journalctl -u cloud-final --no-pager -o short-iso 2>&1 | tail -5
echo "cloud_init_log_tail_begin"
tail -5 /var/log/cloud-init.log 2>&1
' 2>&1)"
    if [ $? = 0 ]; then
      printf '%s\n' "$guest_out" >"$poll_log"
      if [ -z "$shell_first" ]; then
        shell_first="$(now_epoch)"
        echo "epoch=$shell_first event=guest_shell_first_ok attempt=$attempt" >>"$timeline"
      fi
      case "$guest_out" in
        *boot_done=present*)
          if [ -z "$bootdone_first" ]; then
            bootdone_first="$(now_epoch)"
            echo "epoch=$bootdone_first event=boot_done_first_seen attempt=$attempt" >>"$timeline"
            printf '%s\n' "$guest_out" | grep -E 'instance_id=|boot_done_mtime=' >>"$timeline" || true
          fi
          break ;;
      esac
    else
      printf '%s\n' "$guest_out" >"$poll_log"
    fi
    if python3 -c "import sys, time; sys.exit(0 if time.time() >= $deadline else 1)"; then
      echo "epoch=$(now_epoch) event=diagnose_timeout after ${DIAGNOSE_TIMEOUT}s attempts=$attempt boot_done_seen=${bootdone_first:-never}" >>"$timeline"
      break
    fi
    sleep "$HEALTH_POLL_INTERVAL"
  done
  wait "$start_pid" 2>/dev/null
  echo "epoch=$(now_epoch) event=start_returned rc=$(cat "$rc_file" 2>/dev/null || echo unknown)" >>"$timeline"
  {
    echo "evidence: per-poll guest output in $dir/poll-*.log (instance-id, /run/lima-boot-done + mtime, journalctl -u cloud-final tail, /var/log/cloud-init.log tail)"
    echo "distinguish: (i) shell ok early but boot_done/cloud-final much later = SSH up first, provision ran in background; (ii) boot_done/cloud-final timestamps predate this start or instance-id unchanged with no new cloud-final run = provision did not rerun (same instance-id)"
    echo "conclusion: (to be filled from the measured timeline above — not pre-judged)"
  } >>"$timeline"
  cat "$timeline"
  return 0
}

# One boot baseline: stop/start cycles on a VM this run created.
# $1 label, $2 extra start-vm flag ("" = default full converge).
boot_baseline() {
  local label="$1" flag="$2" samples="$OUT_DIR/boot-$1.samples.txt" i t0 t1 dur rc
  : >"$samples"
  i=1
  while [ "$i" -le "$RUNS" ]; do
    confirm "stop VM '$BOOT_VM' (purpose: NIN-780 boot baseline $label, cycle $i/$RUNS)" || return 1
    limactl stop "$BOOT_VM" >"$OUT_DIR/boot-$label-$i.stop.log" 2>&1 || {
      echo "ERROR: limactl stop failed for $BOOT_VM (see boot-$label-$i.stop.log)" >&2; return 1; }
    confirm "start VM '$BOOT_VM' via lima-cli start-vm $flag (purpose: NIN-780 boot baseline $label, cycle $i/$RUNS)" || return 1
    t0="$(now_epoch)"
    if [ -n "$flag" ]; then
      bash "$LIMA_CLI" start-vm "$BOOT_VM" "$flag" >"$OUT_DIR/boot-$label-$i.log" 2>&1; rc=$?
    else
      bash "$LIMA_CLI" start-vm "$BOOT_VM" >"$OUT_DIR/boot-$label-$i.log" 2>&1; rc=$?
    fi
    t1="$(now_epoch)"
    dur="$(python3 -c "print(f'{$t1-$t0:.3f}')")"
    echo "$dur" >>"$samples"
    echo "    boot[$label] cycle $i/$RUNS: ${dur}s (start-vm rc=$rc, log: boot-$label-$i.log)"
    health_probe "boot-$label-$i" "$BOOT_VM"
    [ "$rc" = 0 ] || { echo "ERROR: start-vm failed rc=$rc for $BOOT_VM" >&2; return 1; }
    i=$((i + 1))
  done
  return 0
}

if [ "$DRY_PLAN" = 1 ]; then
  echo "NIN-780 measurement plan (dry run — nothing will be created)"
  echo "  profile: $PROFILE"
  echo "  runs: $RUNS cold + $RUNS warm"
  echo "  out: $OUT_DIR"
  echo "  clear image cache before cold runs: $([ "$CLEAR_CACHE" = 1 ] && echo 'yes (explicit flag)' || echo 'no')"
  echo "  cleanup measured VMs afterwards: $([ "$CLEANUP" = 1 ] && echo 'yes (explicit flag)' || echo 'no (kept, names printed)')"
  for kind in cold warm; do
    i=1
    while [ "$i" -le "$RUNS" ]; do
      echo "  would create VM: $(vm_name "$kind" "$i")  (purpose: $kind timing sample $i/$RUNS, profile=$PROFILE)"
      i=$((i + 1))
    done
  done
  echo "  cache candidates that --clear-image-cache would remove:"
  cache_candidates | sed 's/^/    /'
  echo "  MAIN TABLE — ephemeral baselines (command issued -> health ok=true):"
  echo "  A full create: each cold/warm create above is timed from create-vm"
  echo "    start, then guest nine-lima-health --json is polled every"
  echo "    ${HEALTH_POLL_INTERVAL}s up to ${HEALTH_TIMEOUT}s until ok=true;"
  echo "    record total seconds + freshness_age per poll (absence noted)."
  echo "    Health absent (NIN-783): record create wall time only and state"
  echo "    endpoint health ok=true NOT reached — never dressed up as A."
  echo "  B clone + --fast-start: probe help for clone-vm (S3) and"
  echo "    --fast-start (NIN-781); either unsupported -> unavailable with"
  echo "    the missing piece named, not run, no numbers. Supported:"
  echo "    $RUNS cycle(s) clone nin780-measure-clone-b-<n>-$STAMP-$$ from the"
  echo "    last measure VM, start --fast-start, poll health ok=true;"
  echo "    also clone seconds + clone disk actual vs apparent (du)."
  echo "  C clone + full converge: probe clone-vm (S3); unsupported ->"
  echo "    unavailable (S3 clone), no numbers. Supported: same cycles"
  echo "    with default start-vm path. Clone names nin780-measure-clone-c-*;"
  echo "    collision aborts, create confirmed (--yes skips), cleanup only"
  echo "    under --cleanup (explicit, never default-delete)."
  echo "  AUXILIARY (diagnostics, not the headline): cold/warm create"
  echo "    per-stage distribution above, plus boot baseline 1 (full"
  echo "    converge stop/start via lima-cli start-vm) and boot baseline 2"
  echo "    (--fast-start stop/start; unsupported -> unavailable (NIN-781))."
  echo "  health (NIN-783): also probed after each boot; JSON saved under"
  echo "    OUT/health/ when present, else unavailable without failing."
  if [ "$BOOT_DIAGNOSE" = 1 ]; then
    echo "  boot diagnose: stop (timed) -> plain limactl start in background"
    echo "    -> poll guest read-only every ${HEALTH_POLL_INTERVAL}s up to"
    echo "    ${DIAGNOSE_TIMEOUT}s: /run/lima-boot-done presence+mtime,"
    echo "    instance-id, journalctl -u cloud-final tail, cloud-init.log"
    echo "    tail; timeline distinguishes SSH-early/provision-background"
    echo "    vs provision-not-rerun (same instance-id). Evidence only,"
    echo "    conclusion left blank for measured data. --no-boot-diagnose skips."
  else
    echo "  boot diagnose: skipped (--no-boot-diagnose)"
  fi
  exit 0
fi

export PATH="$HOME/.local/bin:$PATH"
if ! command -v limactl >/dev/null 2>&1; then
  echo "ERROR: limactl not found — measurement needs a Lima host; no numbers were produced" >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: python3 not found — needed to summarise timing JSON" >&2
  exit 1
fi
mkdir -p "$OUT_DIR"

CREATED_NAMES=""
BOOT_VM=""
run_one() {
  local kind="$1" n="$2" name timing_file t0 t1 create_wall
  name="$(vm_name "$kind" "$n")"
  timing_file="$OUT_DIR/${kind}-${n}.timing.json"
  if limactl list --format '{{.Name}}' 2>/dev/null | grep -qx "$name"; then
    echo "ERROR: VM name collision: $name already exists — aborting, existing VM untouched" >&2
    return 1
  fi
  confirm "create VM '$name' (purpose: NIN-780 $kind timing sample $n/$RUNS, profile=$PROFILE, timing -> $timing_file)" || return 1
  t0="$(now_epoch)"
  if bash "$SCRIPT_DIR/create-vm.sh" "$name" --profile "$PROFILE" --timing-json "$timing_file"; then
    t1="$(now_epoch)"
    create_wall="$(python3 -c "print(f'{$t1-$t0:.3f}')")"
    CREATED_NAMES="$CREATED_NAMES $name"
    BOOT_VM="$name"
    echo "    sample recorded: $timing_file (create wall ${create_wall}s)"
    # Baseline A: create start -> health ok=true.
    echo "$create_wall" >>"$OUT_DIR/baseline-a.create-wall.txt"
    health_poll "baseline-a-${kind}-${n}" "$name" "$t0"
    if [ "$HEALTH_RESULT" = ok ]; then
      echo "$HEALTH_TOTAL" >>"$OUT_DIR/baseline-a.samples.txt"
      echo "    baseline[A] $kind-$n: create -> health ok=true ${HEALTH_TOTAL}s"
    else
      echo "    baseline[A] $kind-$n: create wall ${create_wall}s; health $HEALTH_RESULT — endpoint health ok=true NOT reached"
    fi
    printf 'kind=%s n=%s vm=%s create_wall_seconds=%s health=%s total_to_health_ok_seconds=%s\n' \
      "$kind" "$n" "$name" "$create_wall" "$HEALTH_RESULT" "${HEALTH_TOTAL:-not-reached}" \
      >>"$OUT_DIR/baseline-a.records.txt"
    return 0
  fi
  echo "ERROR: create-vm failed for $name (timing JSON, if written: $timing_file)" >&2
  CREATED_NAMES="$CREATED_NAMES $name"
  return 1
}

clear_image_cache() {
  local removed=0 dir
  while IFS= read -r dir; do
    if [ -d "$dir" ]; then
      confirm "delete Lima image download cache: $dir" || return 1
      rm -rf "$dir"
      echo "    removed: $dir"
      removed=1
    fi
  done <<EOF
$(cache_candidates)
EOF
  if [ "$removed" = 0 ]; then
    echo "WARNING: no Lima image download cache directory found; cold runs will reuse any cached image" >&2
  fi
  return 0
}

FAILED=0
for kind in cold warm; do
  i=1
  while [ "$i" -le "$RUNS" ]; do
    if [ "$kind" = cold ] && [ "$CLEAR_CACHE" = 1 ]; then
      clear_image_cache || FAILED=1
    fi
    run_one "$kind" "$i" || FAILED=1
    i=$((i + 1))
  done
done
if [ "$CLEAR_CACHE" = 0 ]; then
  echo "NOTE: --clear-image-cache not given; image download cache was NOT cleared for cold runs"
fi

echo
echo
echo "═══ NIN-780 auxiliary boot baselines (diagnostics) ═══"
if [ -z "$BOOT_VM" ]; then
  echo "boot baselines: unavailable — no VM was successfully created by this run; no numbers"
else
  echo "boot subject VM (created by this run): $BOOT_VM"
  boot_baseline "full-converge" "" || FAILED=1
  if fast_start_supported; then
    boot_baseline "fast-start" "--fast-start" || FAILED=1
  else
    echo "boot baseline --fast-start: unavailable/not-yet-implemented (NIN-781) — not run, no numbers"
    echo "unavailable/not-yet-implemented (NIN-781)" >"$OUT_DIR/boot-fast-start.status"
  fi
fi
python3 - "$OUT_DIR" <<'PYEOF'
import glob, os, statistics, sys
out = sys.argv[1]
for label in ("full-converge", "fast-start"):
    path = os.path.join(out, f"boot-{label}.samples.txt")
    if not os.path.exists(path):
        continue
    values = [float(x) for x in open(path).read().split()]
    if values:
        print(f"boot {label:<14} min {min(values):.3f} median {statistics.median(values):.3f} "
              f"max {max(values):.3f}  samples {values}")
for status in sorted(glob.glob(os.path.join(out, "health", "*.status"))):
    print(f"health {os.path.basename(status)[:-7]}: {open(status).read().strip()}")
PYEOF

echo
echo "═══ NIN-780 baselines B/C (clone) ═══"
if [ -z "$BOOT_VM" ]; then
  echo "baseline B clone+fast-start: unavailable — no VM was successfully created by this run; no numbers"
  echo "baseline C clone+full-converge: unavailable — no VM was successfully created by this run; no numbers"
elif ! clone_supported; then
  echo "baseline B clone+fast-start: unavailable — clone-vm not landed (S3 clone)$(fast_start_supported || echo ' and --fast-start not landed (NIN-781)'); not run, no numbers"
  echo "unavailable — clone-vm not landed (S3 clone)" >"$OUT_DIR/baseline-b-fast-start.status"
  echo "baseline C clone+full-converge: unavailable — clone-vm not landed (S3 clone); not run, no numbers"
  echo "unavailable — clone-vm not landed (S3 clone)" >"$OUT_DIR/baseline-c-full-converge.status"
else
  if fast_start_supported; then
    clone_baseline "b-fast-start" "--fast-start" || FAILED=1
  else
    echo "baseline B clone+fast-start: unavailable — --fast-start not landed (NIN-781); not run, no numbers"
    echo "unavailable — --fast-start not landed (NIN-781)" >"$OUT_DIR/baseline-b-fast-start.status"
  fi
  clone_baseline "c-full-converge" "" || FAILED=1
fi

if [ "$BOOT_DIAGNOSE" = 1 ]; then
  echo
  echo "═══ NIN-780 boot diagnose (evidence timeline) ═══"
  if [ -z "$BOOT_VM" ]; then
    echo "boot diagnose: unavailable — no VM was successfully created by this run"
  else
    boot_diagnose "$BOOT_VM" || FAILED=1
  fi
fi

echo
echo "═══ NIN-780 MAIN TABLE: ephemeral baselines (command -> health ok=true, seconds) ═══"
python3 - "$OUT_DIR" <<'PYEOF'
import os, statistics, sys
out = sys.argv[1]
def samples(name):
    path = os.path.join(out, name)
    if not os.path.exists(path):
        return []
    return [float(x) for x in open(path).read().split()]
def status(name):
    path = os.path.join(out, name)
    return open(path).read().strip() if os.path.exists(path) else None
a = samples("baseline-a.samples.txt")
a_wall = samples("baseline-a.create-wall.txt")
if a:
    print(f"A full create -> health ok   min {min(a):.3f} median {statistics.median(a):.3f} max {max(a):.3f}  samples {a}")
elif a_wall:
    print(f"A full create -> health ok   NOT REACHED (health unavailable/timeout); create wall only min {min(a_wall):.3f} median {statistics.median(a_wall):.3f} max {max(a_wall):.3f}  samples {a_wall}")
else:
    print("A full create -> health ok   no samples")
for label, title in (("b-fast-start", "B clone+fast-start -> health ok"),
                     ("c-full-converge", "C clone+full-converge -> health ok")):
    vals = samples(f"baseline-{label}.samples.txt")
    clone_vals = samples(f"baseline-{label}.clone-seconds.txt")
    st = status(f"baseline-{label}.status")
    if vals:
        print(f"{title:<32} min {min(vals):.3f} median {statistics.median(vals):.3f} max {max(vals):.3f}  samples {vals}")
    elif st:
        print(f"{title:<32} {st}")
    elif clone_vals:
        print(f"{title:<32} endpoint health ok NOT REACHED; clone seconds {clone_vals}")
    else:
        print(f"{title:<32} no samples")
    if clone_vals and vals:
        print(f"  clone-only seconds: {clone_vals}")
PYEOF

echo
echo "═══ NIN-780 auxiliary timing summary (cold/warm create, profile=$PROFILE, seconds) ═══"
python3 - "$OUT_DIR" "$RUNS" <<'PY'
import json, os, statistics, sys
out, runs = sys.argv[1], int(sys.argv[2])
for kind in ("cold", "warm"):
    samples = []
    for n in range(1, runs + 1):
        path = os.path.join(out, f"{kind}-{n}.timing.json")
        try:
            with open(path) as fh:
                samples.append(json.load(fh))
        except Exception as exc:
            print(f"{kind} sample {n}: MISSING/UNREADABLE ({exc})")
    if not samples:
        print(f"{kind}: no samples")
        continue
    stages = []
    for sample in samples:
        for stage in sample.get("stages", []):
            if stage["name"] not in stages:
                stages.append(stage["name"])
    print(f"--- {kind} ({len(samples)} sample(s)) ---")
    print(f"{'stage':<24} {'min':>6} {'median':>7} {'max':>6}  samples")
    for name in stages:
        values = [st["duration_seconds"] for sample in samples
                  for st in sample.get("stages", []) if st["name"] == name]
        print(f"{name:<24} {min(values):>6} {statistics.median(values):>7} "
              f"{max(values):>6}  {values}")
    totals = [sample.get("total_duration_seconds", 0) for sample in samples]
    print(f"{'TOTAL':<24} {min(totals):>6} {statistics.median(totals):>7} "
          f"{max(totals):>6}  {totals}")
PY
SUMMARY_RC=$?

echo
if [ -n "$CREATED_NAMES$CLONE_NAMES" ]; then
  echo "Measured VMs created by this run:$CREATED_NAMES"
  [ -n "$CLONE_NAMES" ] && echo "Measured clones created by this run:$CLONE_NAMES"
  if [ "$CLEANUP" = 1 ]; then
    for name in $CREATED_NAMES $CLONE_NAMES; do
      if confirm "delete measured VM '$name' (--cleanup)"; then
        limactl delete --force "$name" || echo "WARNING: could not delete $name; remove it manually" >&2
      fi
    done
  else
    echo "Kept (no --cleanup). Remove manually with: limactl delete --force <name>"
  fi
fi

[ "$FAILED" = 0 ] && [ "$SUMMARY_RC" = 0 ]
