#!/usr/bin/env bash
# ====================================================================
# proxy.sh — Clash narrow-path helper (NIN-273)
#
# Manages the single-port guest→host proxy path: host detects Clash on
# 127.0.0.1:7890, records a marker for the guest, and holds:
#   guest 127.0.0.1:7890 --ssh -R--> host relay 127.0.0.1:7891
#   (proxy-relay.py, SSRF fence) --filter--> Clash 127.0.0.1:7890
# No hostLoopback, loopback-only binds at every hop, no LAN exposure.
# The relay exists because an HTTP proxy can be asked to connect ANYWHERE:
# without the filter a compromised guest could pivot back into host
# loopback/LAN through Clash (reopening what hostLoopback:false closes).
#
# Usage:
#   proxy.sh detect                 # probe host 7890, write marker (idempotent)
#   proxy.sh ensure [--wait] <vm>   # establish/maintain relay+tunnel per marker
#   proxy.sh sync-env <vm>          # converge session/user-manager env to marker
#   proxy.sh status <vm>            # four-level report
#   proxy.sh stop <vm>              # terminate held tunnel (if any)
#
# Marker file (guest sees it via the read-only shared mount):
#   ~/lima-shared/.proxy-state      # "present|absent" + timestamp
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

PROXY_PORT=7890                 # Clash (upstream)
RELAY_PORT=7891                 # filtering relay (SSRF fence, proxy-relay.py)
GUEST_LISTEN="127.0.0.1:${PROXY_PORT}"   # guest-side tunnel listener (proxy env points here)
HOST_TARGET="127.0.0.1:${RELAY_PORT}"    # ssh -R destination = relay, NOT Clash directly
PROXY_URL="http://127.0.0.1:${PROXY_PORT}"
MARKER="$HOME/lima-shared/.proxy-state"
PID_FILE_DIR="$HOME/.lima"
RELAY_PID_FILE="$PID_FILE_DIR/nine-lima-proxy-relay.pid"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WAIT_TIMEOUT=1200         # --wait: bound for ssh.config + sshd on first boot (image download included)
PROBE_TRIES=20            # post-establish: bound for guest data probe

usage() {
  cat <<'EOF'
用法: proxy.sh <detect|ensure|sync-env|status|stop> [--wait] [vm-name]
  detect             探測 host 127.0.0.1:7890，寫 marker（冇 VM 都得）
  ensure [--wait] <vm>  按 marker 建立/維持 relay(7891)+隧道：
                     guest127.0.0.1:7890 → host relay → Clash7890
                     （--wait: bounded 等待 ssh.config + sshd，供 create 用）
  sync-env <vm>      收斂 env 載體到 marker 狀態（bounce stale ControlMaster +
                     user manager env；converge 之後、skill download 之前跑）
  status <vm>        四級狀態：host7890 / relay / tunnel / guest data probe
  stop <vm>          結束已建立嘅隧道
EOF
  exit 1
}

# --- marker helpers -------------------------------------------------
write_marker() { # $1 = present|absent
  mkdir -p "$(dirname "$MARKER")"
  printf '%s\nupdated=%s\n' "$1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MARKER.tmp"
  mv -f "$MARKER.tmp" "$MARKER"
}

marker_state() { # echoes present|absent|missing
  [ -f "$MARKER" ] || { echo missing; return; }
  head -1 "$MARKER" | grep -qx present && echo present || echo absent
}

host_proxy_up() {
  nc -z -w1 127.0.0.1 "$PROXY_PORT" >/dev/null 2>&1
}

# --- filtering relay (SSRF fence) -------------------------------------
relay_up() {
  nc -z -w1 127.0.0.1 "$RELAY_PORT" >/dev/null 2>&1
}

start_relay() { # idempotent — one host-wide relay serves all VMs
  if relay_up; then
    echo "relay: already listening on 127.0.0.1:${RELAY_PORT}"
    return 0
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
  # kill stale pid if any
  if [ -f "$RELAY_PID_FILE" ]; then
    local old; old="$(cat "$RELAY_PID_FILE" 2>/dev/null || true)"
    [ -n "$old" ] && kill "$old" 2>/dev/null || true
    rm -f "$RELAY_PID_FILE"
  fi
  nohup "$py" "$SCRIPT_DIR/proxy-relay.py" "$RELAY_PORT" "$PROXY_PORT" \
    >>"$PID_FILE_DIR/nine-lima-proxy-relay.log" 2>&1 &
  local pid=$!
  echo "$pid" > "$RELAY_PID_FILE"
  # wait for bind
  local i
  for i in $(seq 1 20); do
    relay_up && { echo "relay: up (pid $pid)127.0.0.1:${RELAY_PORT} → 127.0.0.1:${PROXY_PORT}"; return 0; }
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.5
  done
  echo "relay: ERROR failed to start (see $PID_FILE_DIR/nine-lima-proxy-relay.log)" >&2
  exit 1
}

stop_relay() {
  if [ -f "$RELAY_PID_FILE" ]; then
    local pid; pid="$(cat "$RELAY_PID_FILE" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
      kill "$pid" 2>/dev/null || true
      echo "stop_relay: terminated relay pid $pid"
    fi
    rm -f "$RELAY_PID_FILE"
  fi
  # belt & braces: anything still holding the relay port
  local pids
  pids="$(pgrep -f "proxy-relay\.py ${RELAY_PORT}" || true)"
  for pid in $pids; do
    kill "$pid" 2>/dev/null || true
    echo "stop_relay: terminated stray relay pid $pid"
  done
}

# --- tunnel management ----------------------------------------------
pid_file()  { echo "$PID_FILE_DIR/$1/nine-lima-proxy.pid"; }
log_file()  { echo "$PID_FILE_DIR/$1/nine-lima-proxy.log"; }
ssh_config(){ echo "$PID_FILE_DIR/$1/ssh.config"; }

tunnel_alive() { # $1 = vm — pid exists, is alive, AND is really our ssh -R 7890
  local pf; pf="$(pid_file "$1")"
  [ -f "$pf" ] || return 1
  local pid; pid="$(cat "$pf" 2>/dev/null || true)"
  [ -n "$pid" ] || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  # guard against pid recycling: must be ssh with our -R forward
  ps -p "$pid" -o command= 2>/dev/null | grep -q "ssh .*-R ${GUEST_LISTEN}:${HOST_TARGET}"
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

# Best-effort: remove any stale mux-registered 7890 forward on limactl's
# ControlMaster (class of stale state observed experimentally).
cancel_mux_forward() { # $1 = vm
  local cfg; cfg="$(ssh_config "$1")"
  [ -f "$cfg" ] || return 0
  ssh -F "$cfg" -O cancel -R "$GUEST_LISTEN:$HOST_TARGET" "lima-$1" \
    >/dev/null 2>&1 || true
}

# Kill EVERY dedicated -R tunnel for this vm, regardless of pid-file state.
# Guards against pid-file/holder desync (observed: a stale pid file hid a
# live orphan tunnel that held the guest port and made re-establishment
# silently ride the old path).
kill_vm_tunnels() { # $1 = vm
  local vm="$1" pids pid
  pids="$(pgrep -f "ssh .*-R ${GUEST_LISTEN}:${HOST_TARGET}.*lima-${vm}\$" || true)"
  for pid in $pids; do
    kill "$pid" 2>/dev/null || true
    echo "kill_vm_tunnels[$vm]: terminated orphan/dedicated tunnel pid $pid"
  done
  rm -f "$(pid_file "$vm")"
}

cmd_detect() {
  if host_proxy_up; then
    write_marker present
    echo "detect: host 127.0.0.1:${PROXY_PORT} OPEN → marker=present"
  else
    write_marker absent
    echo "detect: host 127.0.0.1:${PROXY_PORT} closed → marker=absent"
  fi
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
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done

  echo "ensure[$vm]: ERROR tunnel failed to establish or pass data probe (see $(log_file "$vm"))" >&2
  kill "$pid" 2>/dev/null || true
  rm -f "$(pid_file "$vm")"
  exit 1
}

cmd_ensure() { # $1 = --wait|vm, $2 = vm|-
  local wait_mode=0
  if [ "${1:-}" = "--wait" ]; then wait_mode=1; shift; fi
  local vm="${1:?vm name required}"
  local state; state="$(marker_state)"
  if [ "$state" = "missing" ]; then
    cmd_detect
    state="$(marker_state)"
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
#      came back (a layer unset cannot reach) — restarting user@.service
#      cleared them (proven). User services inherit this env.
# sync-env bounces the master only when it is actually stale (idempotent)
# and restarts user@.service only when unset did not stick.
cmd_sync_env() { # $1 = vm
  local vm="${1:?vm name required}"
  local state; state="$(marker_state)"
  if [ "$state" = "missing" ]; then
    echo "sync-env[$vm]: ERROR marker missing — run detect first" >&2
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

  # 3) systemd --user manager: set (present) / unset (absent) the proxy vars.
  #    If unset does not stick (observed: values came back instantly), restart
  #    user@.service — proven to clear them; safe here (no user services run
  #    in this template; sessions survive the restart — verified).
  if [ "$state" = "present" ]; then
    if ! guest_ssh "$vm" "systemctl --user set-environment http_proxy=$PROXY_URL https_proxy=$PROXY_URL HTTP_PROXY=$PROXY_URL HTTPS_PROXY=$PROXY_URL no_proxy=127.0.0.1,localhost,::1 NO_PROXY=127.0.0.1,localhost,::1"; then
      echo "sync-env[$vm]: ERROR systemctl set-environment failed" >&2
      exit 1
    fi
  else
    if ! guest_ssh "$vm" "systemctl --user unset-environment http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY"; then
      echo "sync-env[$vm]: ERROR systemctl unset-environment failed" >&2
      exit 1
    fi
    local leftover
    leftover="$(guest_ssh "$vm" 'systemctl --user show-environment | grep -ci "proxy=" || true')" || leftover="-1"
    if [ "$leftover" != "0" ]; then
      echo "sync-env[$vm]: unset did not stick ($leftover vars) — restarting user@.service"
      if ! guest_ssh "$vm" 'sudo -n systemctl restart "user@$(id -u).service"'; then
        echo "sync-env[$vm]: ERROR user@.service restart failed" >&2
        exit 1
      fi
      sleep 2
      leftover="$(guest_ssh "$vm" 'systemctl --user show-environment | grep -ci "proxy=" || true')" || leftover="-1"
      if [ "$leftover" != "0" ]; then
        echo "sync-env[$vm]: ERROR user manager still has $leftover proxy vars after restart" >&2
        exit 1
      fi
      echo "sync-env[$vm]: user manager cleared via restart"
    fi
  fi

  echo "sync-env[$vm]: OK — session env, ControlMaster, user manager match marker=$state"
}

cmd_status() { # $1 = vm
  local vm="${1:?vm name required}"
  local state; state="$(marker_state)"
  local host_ok=no relay_ok=no tunnel_ok=no guest_ok=no
  host_proxy_up && host_ok=yes
  relay_up && relay_ok=yes
  tunnel_alive "$vm" && tunnel_ok=yes
  guest_forward_up "$vm" && guest_ok=yes
  cat <<EOF
proxy status [$vm]
  marker:              $state
  host 127.0.0.1:${PROXY_PORT} (Clash): ${host_ok}
  relay 127.0.0.1:${RELAY_PORT} (SSRF fence): ${relay_ok}
  tunnel pid alive:    $tunnel_ok
  guest functional:    ${guest_ok} (data probe: absolute-form HTTP via listener)
EOF
  if [ "$state" = "present" ] && { [ "$host_ok" = no ] || [ "$relay_ok" = no ] || [ "$tunnel_ok" = no ] || [ "$guest_ok" = no ]; }; then
    echo "  ⚠️  marker=present but path incomplete — run: proxy.sh ensure $vm"
    return 1
  fi
  if [ "$state" = "absent" ] && [ "$tunnel_ok" = yes ]; then
    echo "  ⚠️  marker=absent but tunnel still held — run: proxy.sh stop $vm"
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
  detect) cmd_detect ;;
  ensure) cmd_ensure $WAIT_FLAG "${1:-}" ;;
  sync-env) cmd_sync_env "${1:-}" ;;
  status) cmd_status "${1:-}" ;;
  stop)   cmd_stop "${1:-}" ;;
  *) usage ;;
esac
