#!/usr/bin/env bash
# ====================================================================
# proxy.sh — Clash narrow-path helper (NIN-273)
#
# Manages the single-port guest→host proxy path. The proxy port comes ONLY
# from the --proxy flag (Decision 2026-12-02: never auto-detected — no probe
# of 7890 or any other port); create-vm/start-vm writes it to the marker
# BEFORE limactl start, and everything downstream reads the marker:
#   guest 127.0.0.1:<port> --ssh -R--> host relay 127.0.0.1:7891
#   (proxy-relay.py, SSRF fence) --filter--> Clash 127.0.0.1:<port>
# No hostLoopback, loopback-only binds at every hop, no LAN exposure.
# The relay exists because an HTTP proxy can be asked to connect ANYWHERE:
# without the filter a compromised guest could pivot back into host
# loopback/LAN through Clash (reopening what hostLoopback:false closes).
# 7891 (relay) is INTERNAL and fixed; the user-facing port is whatever
# --proxy was given (validated 1-65535, never defaulted, 7891 reserved).
#
# Usage:
#   proxy.sh marker <present|absent> [port]  # write marker (flag-driven, no probe)
#   proxy.sh ensure [--wait] <vm>   # establish/maintain relay+tunnel per marker
#   proxy.sh sync-env <vm>          # converge session/user-manager env to marker
#   proxy.sh status <vm>            # report (present: four-level path check)
#   proxy.sh stop <vm>              # terminate held tunnel (if any)
#
# Marker file (guest sees it via the read-only shared mount):
#   ~/lima-shared/.proxy-state      # "present" + "port=<N>" | "absent", + timestamp
#
# Design notes (proven on real VMs, 2026-12-01):
# - DEDICATED ssh connection (ControlPath=none): riding limactl's
#   ControlMaster mux leaves stale forwards behind after the client dies
#   (observed experimentally) and ties tunnel lifetime to the mux master.
# - Probes are DATA-level: sshd accepts a TCP connection to a forward even
#   when the host side is dead, so a bare /dev/tcp probe gives false
#   positives (observed experimentally). The probe sends a real absolute-form
#   HTTP request and requires a response line back. Uses bash builtins only —
#   curl may not exist yet on first boot before provisioning.
# - tunnel_alive also verifies the pid is really our ssh -R process,
#   so a recycled pid can never be killed by mistake.
# ====================================================================
set -euo pipefail

export PATH="$HOME/.local/bin:$PATH"

RELAY_PORT=7891                 # filtering relay (SSRF fence, proxy-relay.py) — INTERNAL, fixed
HOST_TARGET="127.0.0.1:${RELAY_PORT}"    # ssh -R destination = relay, NOT Clash directly
# Populated by load_marker_port() from the marker — the port is ONLY ever
# user-specified (--proxy), never probed/defaulted (Decision 2026-12-02).
PROXY_PORT=""                   # Clash (upstream), from marker
GUEST_LISTEN=""                 # guest-side tunnel listener 127.0.0.1:<port>
PROXY_URL=""                    # http://127.0.0.1:<port>
MARKER="$HOME/lima-shared/.proxy-state"
PID_FILE_DIR="$HOME/.lima"
RELAY_PID_FILE="$PID_FILE_DIR/nine-lima-proxy-relay.pid"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WAIT_TIMEOUT=1200         # --wait: bound for ssh.config + sshd on first boot (image download included)
PROBE_TRIES=20            # post-establish: bound for guest data probe

usage() {
  cat <<'EOF'
用法: proxy.sh <marker|ensure|sync-env|status|stop> [--wait] [vm-name]
  marker <present|absent> [port]  寫 marker（present 必須帶 port1-65535；
                     由 create-vm/start-vm 按 --proxy 傳入，冇探測）
  ensure [--wait] <vm>  按 marker 建立/維持 relay(7891)+隧道：
                     guest127.0.0.1:<port> → host relay → Clash<port>
                     （--wait: bounded 等待 ssh.config + sshd，供 create 用）
  sync-env <vm>      收斂 env 載體到 marker 狀態（bounce stale ControlMaster +
                     user manager env；converge 之後、skill download 之前跑）
  status <vm>        狀態報告（present: host/relay/tunnel/guest data probe）
  stop <vm>          結束已建立嘅隧道
EOF
  exit 1
}

# --- marker helpers -------------------------------------------------
write_marker() { # $1 = present|absent, $2 = port (required when present)
  local state="$1" port="${2:-}"
  mkdir -p "$(dirname "$MARKER")"
  if [ "$state" = "present" ]; then
    printf 'present\nport=%s\nupdated=%s\n' "$port" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MARKER.tmp"
  else
    printf 'absent\nupdated=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MARKER.tmp"
  fi
  mv -f "$MARKER.tmp" "$MARKER"
}

marker_state() { # echoes present|absent|missing
  [ -f "$MARKER" ] || { echo missing; return; }
  head -1 "$MARKER" | grep -qx present && echo present || echo absent
}

marker_port() { # echoes port=N value when marker=present, else empty
  [ -f "$MARKER" ] || return 0
  sed -n 's/^port=//p' "$MARKER" | head -1
}

# Populate PROXY_PORT/GUEST_LISTEN/PROXY_URL from the marker.
# rc=0: loaded (present with valid port, or absent → empty)
# rc=2: marker=present but port missing/invalid → caller must hard-fail
#       (never guess a port — Decision 2026-12-02: no defaults)
load_marker_port() {
  PROXY_PORT=""; GUEST_LISTEN=""; PROXY_URL=""
  local state; state="$(marker_state)"
  [ "$state" = "present" ] || return 0
  local port; port="$(marker_port)"
  if ! printf '%s' "$port" | grep -qE '^[1-9][0-9]{0,4}$' || [ "$port" -gt 65535 ]; then
    echo "marker: ERROR marker=present but port='$port' missing/invalid (1-65535 required)" >&2
    return 2
  fi
  PROXY_PORT="$port"
  GUEST_LISTEN="127.0.0.1:${PROXY_PORT}"
  PROXY_URL="http://127.0.0.1:${PROXY_PORT}"
  return 0
}

cmd_marker() { # $1 = present|absent, $2 = port
  local state="${1:-}" port="${2:-}"
  case "$state" in
    present)
      if ! printf '%s' "$port" | grep -qE '^[1-9][0-9]{0,4}$' || [ "$port" -gt 65535 ]; then
        echo "marker: ERROR present 需要有效 port（1-65535 整數），收到 '$port'" >&2
        echo "  （冇預設值 — 傳 --proxy <port> 入 create-vm/start-vm）" >&2
        exit 1
      fi
      if [ "$port" = "$RELAY_PORT" ]; then
        echo "marker: ERROR port=$port 係 SSRF relay 專用（7891），唔可以用作 proxy port" >&2
        echo "  （relay 同 Clash 會撞位，anti-leak gate 會假陽性）" >&2
        exit 1
      fi
      write_marker present "$port"
      echo "marker: present port=${port}（用戶指定，非探測）"
      ;;
    absent)
      write_marker absent
      echo "marker: absent（direct outbound）"
      ;;
    *)
      echo "marker: ERROR 用法: proxy.sh marker <present|absent> [port]" >&2
      exit 1
      ;;
  esac
}

host_proxy_up() { # probes the USER-SPECIFIED port from the marker (not a detection scan)
  [ -n "$PROXY_PORT" ] || return 1
  nc -z -w1 127.0.0.1 "$PROXY_PORT" >/dev/null 2>&1
}

# Numeric pids only. Bash's kill is a builtin, so it ignores a PATH stub and
# cannot be told apart from a real signal in tests. Disable the builtin once
# and use the external kill (production PATH, or a test double).
pid_signal() {
  enable -n kill 2>/dev/null || true
  kill "$@"
}

# --- filtering relay (SSRF fence) -------------------------------------
# True when pid is a live nine-lima proxy-relay.py on RELAY_PORT.
# TCP 7891 alone is not identity: a foreign socks listener (MuCloud) can
# own that port while marker=absent. pgrep's own argv contains the search
# text, so ignore pgrep and require the script's listen/upstream shape.
relay_pid_is_ours() {
  local pid="${1:-}" cmd
  [ -n "$pid" ] || return 1
  pid_signal -0 "$pid" 2>/dev/null || return 1
  cmd="$(ps -p "$pid" -o command= 2>/dev/null || true)"
  case "$cmd" in
    pgrep\ *|*/pgrep\ *) return 1 ;;
  esac
  printf '%s\n' "$cmd" | grep -E -q "(^|[[:space:]])([^[:space:]]*/)?proxy-relay\\.py[[:space:]]+${RELAY_PORT}[[:space:]]+[0-9]+([[:space:]]|\$)"
}

# Our SSRF relay process is present (pidfile and/or cmdline). A listener on
# 127.0.0.1:7891 that is not this process must not count as the relay.
relay_up() {
  local pid candidate
  if [ -f "$RELAY_PID_FILE" ]; then
    pid="$(tr -cd '0-9' < "$RELAY_PID_FILE" 2>/dev/null || true)"
    if relay_pid_is_ours "$pid"; then
      return 0
    fi
  fi
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    if relay_pid_is_ours "$candidate"; then
      return 0
    fi
  done < <(pgrep -f "proxy-relay\\.py ${RELAY_PORT}" || true)
  return 1
}

# True only when the process that is actually listening on the relay port
# is our proxy-relay. nc -z is not enough: a foreign 7891 listener would
# look bound while our process is still starting or has failed to bind.
relay_bound() {
  local pid
  command -v lsof >/dev/null 2>&1 || return 1
  while IFS= read -r pid; do
    [ -n "$pid" ] || continue
    if relay_pid_is_ours "$pid"; then
      return 0
    fi
  done < <(lsof -nP -iTCP:"$RELAY_PORT" -sTCP:LISTEN 2>/dev/null | awk 'NR>1 {print $2}')
  return 1
}

start_relay() { # idempotent — one host-wide relay serves all VMs (marker port)
  local want_up="${PROXY_PORT:?start_relay: load_marker_port first}"
  if relay_up; then
    # relay is host-wide: if its upstream ≠ current marker port, restart it
    local cur_up
    cur_up="$(relay_upstream)"
    if [ "$cur_up" = "$want_up" ]; then
      echo "relay: already listening on 127.0.0.1:${RELAY_PORT} → 127.0.0.1:${want_up}"
      return 0
    fi
    echo "relay: upstream changed (${cur_up:-?} → ${want_up}) — restarting"
    stop_relay
  fi
  local py
  py="$(command -v python3 || true)"
  if [ -z "$py" ]; then
    echo "relay: ERROR python3 not found (required for the SSRF fence)" >&2
    exit 1
  fi
  if [ ! -f "$SCRIPT_DIR/proxy-relay.py" ]; then
    echo "relay: ERROR missing $SCRIPT_DIR/proxy-relay.py" >&2
    exit 1
  fi
  # Drop a stale pidfile. Kill only when it still names our relay;
  # a recycled pid (foreign 7891 listener) must be left alone.
  if [ -f "$RELAY_PID_FILE" ]; then
    local old; old="$(cat "$RELAY_PID_FILE" 2>/dev/null || true)"
    if relay_pid_is_ours "$old"; then
      pid_signal "$old" 2>/dev/null || true
    fi
    rm -f "$RELAY_PID_FILE"
  fi
  nohup "$py" "$SCRIPT_DIR/proxy-relay.py" "$RELAY_PORT" "$want_up" \
    >>"$PID_FILE_DIR/nine-lima-proxy-relay.log" 2>&1 &
  local pid=$!
  echo "$pid" > "$RELAY_PID_FILE"
  # wait until OUR process owns the listen socket, not merely until 7891 accepts
  local i
  for i in $(seq 1 20); do
    relay_bound && { echo "relay: up (pid $pid)127.0.0.1:${RELAY_PORT} → 127.0.0.1:${want_up}"; return 0; }
    pid_signal -0 "$pid" 2>/dev/null || break
    sleep 0.5
  done
  echo "relay: ERROR failed to start (see $PID_FILE_DIR/nine-lima-proxy-relay.log)" >&2
  exit 1
}

relay_upstream() { # echoes upstream port of the running relay, else empty
  [ -f "$RELAY_PID_FILE" ] || return 0
  local pid; pid="$(cat "$RELAY_PID_FILE" 2>/dev/null || true)"
  relay_pid_is_ours "$pid" || { echo ""; return 0; }
  # cmdline: ... proxy-relay.py <listen> <upstream>
  ps -p "$pid" -o command= 2>/dev/null | awk '{print $NF}'
}

stop_relay() {
  if [ -f "$RELAY_PID_FILE" ]; then
    local pid; pid="$(cat "$RELAY_PID_FILE" 2>/dev/null || true)"
    if relay_pid_is_ours "$pid"; then
      pid_signal "$pid" 2>/dev/null || true
      echo "stop_relay: terminated relay pid $pid"
    fi
    rm -f "$RELAY_PID_FILE"
  fi
  # Stray nine-lima relays only. Do not signal a foreign process that
  # happens to listen on TCP 7891.
  local pids pid
  pids="$(pgrep -f "proxy-relay\\.py ${RELAY_PORT}" || true)"
  for pid in $pids; do
    relay_pid_is_ours "$pid" || continue
    pid_signal "$pid" 2>/dev/null || true
    echo "stop_relay: terminated stray relay pid $pid"
  done
}

# --- tunnel management ----------------------------------------------
pid_file()  { echo "$PID_FILE_DIR/$1/nine-lima-proxy.pid"; }
log_file()  { echo "$PID_FILE_DIR/$1/nine-lima-proxy.log"; }
ssh_config(){ echo "$PID_FILE_DIR/$1/ssh.config"; }

tunnel_alive() { # $1 = vm — pid exists, is alive, AND is really our ssh -R
  local pf; pf="$(pid_file "$1")"
  [ -f "$pf" ] || return 1
  local pid; pid="$(cat "$pf" 2>/dev/null || true)"
  [ -n "$pid" ] || return 1
  pid_signal -0 "$pid" 2>/dev/null || return 1
  # guard against pid recycling: must be ssh with our -R to the fixed relay
  # side (port-agnostic on the guest side — works for any marker port).
  # [0-9][0-9]* not [0-9]+ / [0-9]\+: portable across grep(BRE)/pgrep(ERE).
  ps -p "$pid" -o command= 2>/dev/null | grep -q "ssh .*-R 127\.0\.0\.1:[0-9][0-9]*:127\.0\.0\.1:${RELAY_PORT}"
}

# Run a command in the guest over a DEDICATED ssh connection (never the mux).
guest_ssh() { # $1 = vm, rest = command
  local vm="$1"; shift
  local cfg; cfg="$(ssh_config "$vm")"
  [ -f "$cfg" ] || return 1
  ssh -F "$cfg" -o ControlPath=none -o ConnectTimeout=5 -o BatchMode=yes \
    "lima-$vm" "$@" 2>/dev/null
}

# Data-level probe: send a REAL absolute-form HTTP request through the guest
# listener and require a response line. bash builtins only (curl may not
# exist on first boot). Absolute-form (GET http://host/...) matters: the
# host-side relay (proxy-relay.py) rejects origin-form, and we must exercise
# the FULL path guest→tunnel→relay→Clash — a relay-only 403 would be a
# false positive if Clash were dead (Clash-down ⇒ connection closed ⇒ no
# response line ⇒ probe fails, which is what we want).
# Distinguishes:
#   functional tunnel  → HTTP status line read back → rc=0
#   stale/dead forward → sshd accepts, host side fails, EOF → rc!=0
#   no listener        → connect refused → rc!=0
guest_forward_up() { # $1 = vm
  guest_ssh "$1" bash -c '
    exec 3<>/dev/tcp/127.0.0.1/'"$PROXY_PORT"' 2>/dev/null || exit 1
    printf "GET http://example.com/ HTTP/1.0\r\nHost: example.com\r\n\r\n" >&3 || exit 1
    IFS= read -r -t 10 line <&3 || exit 1
    [ -n "$line" ]
  '
}

# sshd up? (used by --wait before establishing)
guest_ssh_up() { # $1 = vm
  local cfg; cfg="$(ssh_config "$1")"
  [ -f "$cfg" ] || return 1
  ssh -F "$cfg" -o ControlPath=none -o ConnectTimeout=3 -o BatchMode=yes \
    "lima-$1" true >/dev/null 2>&1
}

# Best-effort: remove any stale mux-registered forward on limactl's
# ControlMaster (class of stale state observed experimentally).
# Uses the marker's current port; when the marker is absent we cannot know
# the old spec, so it no-ops (kill_vm_tunnels still kills the dedicated
# tunnel port-agnostically — see below).
cancel_mux_forward() { # $1 = vm
  [ -n "$GUEST_LISTEN" ] || return 0
  local cfg; cfg="$(ssh_config "$1")"
  [ -f "$cfg" ] || return 0
  ssh -F "$cfg" -O cancel -R "$GUEST_LISTEN:$HOST_TARGET" "lima-$1" \
    >/dev/null 2>&1 || true
}

# Kill EVERY dedicated -R tunnel for this vm, regardless of pid-file state
# AND regardless of which guest port it holds (pattern anchors on the fixed
# relay side 127.0.0.1:7891): guards against pid-file/holder desync and
# against a marker port change leaving the old-port tunnel behind.
kill_vm_tunnels() { # $1 = vm
  local vm="$1" pids pid
  pids="$(pgrep -f "ssh .*-R 127\.0\.0\.1:[0-9][0-9]*:127\.0\.0\.1:${RELAY_PORT}.*lima-${vm}\$" || true)"
  for pid in $pids; do
    pid_signal "$pid" 2>/dev/null || true
    echo "kill_vm_tunnels[$vm]: terminated orphan/dedicated tunnel pid $pid"
  done
  rm -f "$(pid_file "$vm")"
}

# Establish (or re-establish) the tunnel for $1 (vm): full teardown of any
# existing/orphan listeners (kill_vm_tunnels also heals pid-file desync),
# clear mux-registered leftovers, start a dedicated ssh -R, confirm with a
# DATA probe. Exits non-zero on failure — anti-leak semantics: the caller
# must never continue as if the path were up.
establish_tunnel() {
  local vm="$1"
  kill_vm_tunnels "$vm"
  cancel_mux_forward "$vm"
  sleep 1

  local cfg; cfg="$(ssh_config "$vm")"
  if [ ! -f "$cfg" ]; then
    echo "ensure[$vm]: ERROR missing $cfg (VM not started?)" >&2
    exit 1
  fi
  mkdir -p "$PID_FILE_DIR/$vm"

  # Dedicated connection (ControlPath=none): tunnel lifetime bound to the VM
  # only, not to limactl's multiplex master.
  nohup ssh -F "$cfg" \
    -o ControlPath=none \
    -N -R "$GUEST_LISTEN:$HOST_TARGET" \
    -o ExitOnForwardFailure=yes \
    -o ServerAliveInterval=15 \
    -o ServerAliveCountMax=3 \
    -o BatchMode=yes \
    "lima-$vm" >>"$(log_file "$vm")" 2>&1 &
  local pid=$!
  echo "$pid" > "$(pid_file "$vm")"

  # ExitOnForwardFailure guarantees the remote listener bound; confirm the
  # DATA path carries traffic (bounded).
  local i
  for i in $(seq 1 "$PROBE_TRIES"); do
    if guest_forward_up "$vm"; then
      echo "ensure[$vm]: tunnel up (pid $pid) guest ${GUEST_LISTEN} → host ${HOST_TARGET} (data probe OK)"
      return 0
    fi
    pid_signal -0 "$pid" 2>/dev/null || break
    sleep 1
  done

  echo "ensure[$vm]: ERROR tunnel failed to establish or pass data probe (see $(log_file "$vm"))" >&2
  pid_signal "$pid" 2>/dev/null || true
  rm -f "$(pid_file "$vm")"
  exit 1
}

cmd_ensure() { # $1 = --wait|vm, $2 = vm|-
  local wait_mode=0
  if [ "${1:-}" = "--wait" ]; then wait_mode=1; shift; fi
  local vm="${1:?vm name required}"
  local state; state="$(marker_state)"
  if [ "$state" = "missing" ]; then
    # Decision 2026-12-02: NEVER probe/auto-detect. Marker is written only
    # by create-vm/start-vm from --proxy. Missing here = caller error.
    echo "ensure[$vm]: ERROR marker missing ($MARKER) — run create-vm/start-vm first" >&2
    echo "  （冇 auto-detect：port 只可以嚟自 --proxy <port>）" >&2
    exit 1
  fi
  if ! load_marker_port; then
    echo "ensure[$vm]: ERROR invalid marker port (see above) — recreate with --proxy <port>" >&2
    exit 1
  fi

  if [ "$state" = "absent" ]; then
    cmd_stop "$vm"
    stop_relay
    echo "ensure[$vm]: marker=absent → no tunnel, no relay (direct network)"
    return 0
  fi

  # present: anti-leak gate FIRST (no relay, no tunnel if Clash is down),
  # then the SSRF fence must be up BEFORE the tunnel (tunnel targets it)
  if ! host_proxy_up; then
    echo "ensure[$vm]: ERROR marker=present but host 127.0.0.1:${PROXY_PORT} is down" >&2
    echo "  (anti-leak: refusing to leave the guest without its proxy path)" >&2
    exit 1
  fi
  start_relay

  # present + --wait: bounded wait for ssh.config and sshd (first boot /
  # restart race — limactl start creates the config, sshd starts during
  # cloud-init, our system provision waits for the tunnel afterwards).
  if [ "$wait_mode" = 1 ]; then
    local cfg elapsed=0
    cfg="$(ssh_config "$vm")"
    echo "ensure[$vm]: waiting up to ${WAIT_TIMEOUT}s for ssh (config + sshd)..."
    while ! guest_ssh_up "$vm"; do
      elapsed=$((elapsed + 2))
      if [ "$elapsed" -ge "$WAIT_TIMEOUT" ]; then
        echo "ensure[$vm]: ERROR ssh not ready after ${WAIT_TIMEOUT}s (marker=present, no tunnel possible)" >&2
        exit 1
      fi
      sleep 2
    done
    echo "ensure[$vm]: ssh ready after ~${elapsed}s"
  fi

  # establish if needed (idempotent no-op when already functional)
  if tunnel_alive "$vm" && guest_forward_up "$vm"; then
    echo "ensure[$vm]: tunnel already functional"
  else
    establish_tunnel "$vm"
  fi

  # --wait = supervise until terminated. WHY this exists: Lima's first-boot
  # boot.Linux/07-etc-environment.sh runs `loginctl terminate-user` when
  # /etc/environment changes — killing ALL user sessions including this
  # tunnel ~11s into boot (observed empirically on nin273-proof: sshd@6
  # SIGTERM at +11s). The guest's converge waits for the tunnel, so we
  # must detect the kill and re-establish while limactl start is running.
  # create-vm terminates this supervisor after start returns; the tunnel
  # itself (nohup ssh) outlives us.
  if [ "$wait_mode" = 1 ]; then
    echo "ensure[$vm]: supervising tunnel until terminated (auto re-establish on loss)..."
    while true; do
      sleep 5
      if tunnel_alive "$vm" && guest_forward_up "$vm"; then
        continue
      fi
      echo "ensure[$vm]: tunnel lost — re-establishing"
      if ! host_proxy_up; then
        echo "ensure[$vm]: ERROR Clash died while supervising (anti-leak: no direct fallback)" >&2
        exit 1
      fi
      start_relay
      establish_tunnel "$vm"
      echo "ensure[$vm]: re-established"
    done
  fi
  return 0
}

cmd_stop() { # $1 = vm
  local vm="${1:?vm name required}"
  load_marker_port || true   # best-effort: sets GUEST_LISTEN for the mux cancel
  kill_vm_tunnels "$vm"
  cancel_mux_forward "$vm"
  echo "stop[$vm]: tunnel state cleared"
}

# sync-env <vm>: converge the two long-lived env carriers to the marker state.
# WHY (proof run #2, Path B): converge rewrites /etc/environment, but two
# carriers keep the OLD value afterwards —
#   1. limactl's ControlMaster mux: pam_env freezes each session's env at
#      CONNECT time, so every later `limactl shell` rides a stale env
#      (observed: fresh ssh had 0 proxy vars, mux had 6 → curl inside
#      limactl shell chased the dead proxy → verify direct-outbound failed);
#   2. systemd --user manager: `unset-environment` returned 0 yet the values
#      came back (a layer unset cannot reach). Reboot/provisioning clears it.
# sync-env bounces the master only when it is actually stale (idempotent)
# and fails rather than using a privileged user-manager restart fallback.
cmd_sync_env() { # $1 = vm
  local vm="${1:?vm name required}"
  local state; state="$(marker_state)"
  if [ "$state" = "missing" ]; then
    echo "sync-env[$vm]: ERROR marker missing — run create-vm/start-vm first" >&2
    exit 1
  fi
  if ! load_marker_port; then
    echo "sync-env[$vm]: ERROR invalid marker port (see above)" >&2
    exit 1
  fi
  local cfg; cfg="$(ssh_config "$vm")"
  if [ ! -f "$cfg" ]; then
    echo "sync-env[$vm]: ERROR missing $cfg (VM not started?)" >&2
    exit 1
  fi

  local expected=""
  [ "$state" = "present" ] && expected="$PROXY_URL"

  # 1) ground truth: a FRESH session must already match the marker —
  #    otherwise guest config files are not converged (run converge first;
  #    bouncing a mux cannot fix wrong files).
  local fresh
  fresh="$(ssh -F "$cfg" -o ControlPath=none -o ConnectTimeout=5 -o BatchMode=yes \
    "lima-$vm" 'bash -lc "printf %s [\$http_proxy]"' 2>/dev/null)" || {
    echo "sync-env[$vm]: ERROR cannot reach guest (fresh probe failed)" >&2
    exit 1
  }
  # strip the [ ] we print around the value
  fresh="${fresh#[}"; fresh="${fresh%]}"
  if [ "$fresh" != "$expected" ]; then
    echo "sync-env[$vm]: ERROR fresh session http_proxy='$fresh' != marker=$state (expect '$expected')" >&2
    echo "  guest config not converged — run converge first (lima-cli create-vm $vm)" >&2
    exit 1
  fi

  # 2) ControlMaster: bounce only when it serves a different env than a
  #    fresh session (stale master = every limactl shell inherits old env).
  #    `ssh -O exit` closes the master; next limactl shell reconnects with
  #    current env. The dedicated tunnel uses ControlPath=none → unaffected.
  local mux
  mux="$(ssh -F "$cfg" -o ConnectTimeout=5 -o BatchMode=yes \
    "lima-$vm" 'bash -lc "printf %s [\$http_proxy]"' 2>/dev/null)" || {
    echo "sync-env[$vm]: ERROR cannot reach guest (mux probe failed)" >&2
    exit 1
  }
  mux="${mux#[}"; mux="${mux%]}"
  if [ "$mux" != "$fresh" ]; then
    echo "sync-env[$vm]: stale ControlMaster (mux='$mux' fresh='$fresh') — bouncing"
    ssh -F "$cfg" -O exit "lima-$vm" >/dev/null 2>&1 || true
    sleep 1
    mux="$(ssh -F "$cfg" -o ConnectTimeout=5 -o BatchMode=yes \
      "lima-$vm" 'bash -lc "printf %s [\$http_proxy]"' 2>/dev/null)" || {
      echo "sync-env[$vm]: ERROR re-probe after bounce failed" >&2
      exit 1
    }
    mux="${mux#[}"; mux="${mux%]}"
    if [ "$mux" != "$fresh" ]; then
      echo "sync-env[$vm]: ERROR mux still stale after bounce (mux='$mux' fresh='$fresh')" >&2
      exit 1
    fi
    echo "sync-env[$vm]: ControlMaster bounced — limactl shell now sees '$fresh'"
  fi

  # 3) systemd --user manager: reload user-environment generators first (so any
  #    Lima 07-etc-environment proxy vars purged from /etc/environment by
  #    nine-lima-proxy-converge are dropped from the generator layer), then
  #    set (present) / unset (absent) the proxy vars. This is entirely user-side.
  if ! guest_ssh "$vm" "systemctl --user daemon-reload"; then
    echo "sync-env[$vm]: ERROR systemctl --user daemon-reload failed" >&2
    exit 1
  fi
  if [ "$state" = "present" ]; then
    if ! guest_ssh "$vm" "systemctl --user set-environment http_proxy=$PROXY_URL https_proxy=$PROXY_URL HTTP_PROXY=$PROXY_URL HTTPS_PROXY=$PROXY_URL no_proxy=127.0.0.1,localhost,::1 NO_PROXY=127.0.0.1,localhost,::1"; then
      echo "sync-env[$vm]: ERROR systemctl set-environment failed" >&2
      exit 1
    fi
  else
    if ! guest_ssh "$vm" "systemctl --user unset-environment http_proxy https_proxy ftp_proxy all_proxy no_proxy HTTP_PROXY HTTPS_PROXY FTP_PROXY ALL_PROXY NO_PROXY"; then
      echo "sync-env[$vm]: ERROR systemctl unset-environment failed" >&2
      exit 1
    fi
    local leftover
    leftover="$(guest_ssh "$vm" 'systemctl --user show-environment | grep -ci "proxy=" || true')" || leftover="-1"
    if [ "$leftover" != "0" ]; then
      echo "sync-env[$vm]: ERROR user manager remains stale after unset ($leftover proxy vars)" >&2
      if [ "$state" = present ]; then
        echo "  restart through provisioning: lima-cli start-vm $vm --proxy $PROXY_PORT" >&2
      else
        echo "  restart through provisioning: lima-cli start-vm $vm" >&2
      fi
      exit 1
    fi
  fi

  # NIN-275: a configured OpenCode service inherits the marker-derived
  # user-manager environment only when started/restarted. Do not detect or
  # derive proxy state here; restart configured units after the sync above.
  if guest_ssh "$vm" 'systemctl --user is-enabled nine-lima-opencode-backend.service >/dev/null 2>&1'; then
    if ! guest_ssh "$vm" 'systemctl --user restart nine-lima-opencode-backend.service nine-lima-opencode-access.service'; then
      echo "sync-env[$vm]: ERROR OpenCode service restart failed after environment convergence" >&2
      exit 1
    fi
    echo "sync-env[$vm]: configured OpenCode services restarted with marker=$state env"
  fi

  echo "sync-env[$vm]: OK — session env, ControlMaster, user manager match marker=$state"
}

cmd_status() { # $1 = vm
  local vm="${1:?vm name required}"
  local state; state="$(marker_state)"
  if [ "$state" = "missing" ]; then
    echo "proxy status [$vm]"
    echo "  marker:              missing ($MARKER)"
    echo "  ⚠️  marker missing — run create-vm/start-vm（marker 只由 --proxy flag 寫入，冇 auto-detect）"
    return 1
  fi
  local port_note="(no port — marker ${state})"
  if [ "$state" = "present" ]; then
    if load_marker_port; then
      port_note="$PROXY_PORT"
    else
      port_note="INVALID (see marker)"
    fi
  fi
  local host_ok=no relay_ok=no tunnel_ok=no guest_ok=no
  if [ "$state" = "present" ] && [ -n "$PROXY_PORT" ]; then
    host_proxy_up && host_ok=yes
    guest_forward_up "$vm" && guest_ok=yes
  fi
  relay_up && relay_ok=yes
  tunnel_alive "$vm" && tunnel_ok=yes
  cat <<EOF
proxy status [$vm]
  marker:              $state (port: ${port_note})
  host 127.0.0.1:${port_note} (Clash): ${host_ok}
  relay 127.0.0.1:${RELAY_PORT} (SSRF fence): ${relay_ok}
  tunnel pid alive:    $tunnel_ok
  guest functional:    ${guest_ok} (data probe: absolute-form HTTP via listener)
EOF
  if [ "$state" = "present" ] && { [ "$host_ok" = no ] || [ "$relay_ok" = no ] || [ "$tunnel_ok" = no ] || [ "$guest_ok" = no ]; }; then
    echo "  ⚠️  marker=present but path incomplete — run: proxy.sh ensure $vm"
    return 1
  fi
  if [ "$state" = "absent" ] && { [ "$tunnel_ok" = yes ] || [ "$relay_ok" = yes ]; }; then
    echo "  ⚠️  marker=absent 但 tunnel/relay 仲喺度 — run: proxy.sh ensure $vm"
    return 1
  fi
  echo "  OK"
}

# --- arg parsing: [--wait] may appear before or after the vm name -----
ARGS=()
WAIT_FLAG=""
for a in "$@"; do
  if [ "$a" = "--wait" ]; then WAIT_FLAG="--wait"; else ARGS+=("$a"); fi
done
cmd="${ARGS[0]:-}"; [ -n "$cmd" ] || usage
set -- "${ARGS[@]:1}"
case "$cmd" in
  marker) cmd_marker "${1:-}" "${2:-}" ;;
  ensure) cmd_ensure $WAIT_FLAG "${1:-}" ;;
  sync-env) cmd_sync_env "${1:-}" ;;
  status) cmd_status "${1:-}" ;;
  stop)   cmd_stop "${1:-}" ;;
  *) usage ;;
esac
