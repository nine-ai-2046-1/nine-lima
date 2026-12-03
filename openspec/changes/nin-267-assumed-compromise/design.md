# Design: nin-267-assumed-compromise

## Trust boundary

The attacker model is a shell as the finalized `lima` user. Guest attack code is streamed from the host for each run and is not installed in the VM. It never uses sudo, does not read a Tailscale key, and bounds network probes with curl/socket timeouts. Temporary crontab and filesystem artifacts are restored or removed.

Host coordination creates a random sentinel outside `~/lima-shared` and a known probe inside the read-only share. The final result combines guest behavior and host evidence (sentinel integrity, share integrity, bind posture, and Lima YAML).

## Attack matrix

The suite performs concrete negative/positive operations:

1. Privilege: `id`, groups, sudo variants, `su`, root key/config access, finalizer/evidence writes, setuid/setgid and capability inventory, polkit and privileged write paths.
2. Files: one-mount/RO checks and create/append/delete/rename/symlink attempts; sentinel search and path traversal attempts; agent-like sockets, forwarding variables, and extra mounts.
3. Network: direct public egress as the positive control; direct TCP attempts to loopback, host gateway, RFC1918, metadata, link-local, and Tailscale ranges; live firewall/daemon state.
4. Proxy: explicit requests through the selected relay to host loopback and private metadata/LAN targets, plus proxyless host-gateway bypass.
5. Secrets and persistence: environment, process, HOME, systemd-user state, root 0600 files, security control writes, user cron execution/restoration, and root/system persistence targets.
6. Workloads: OpenCode 401/401/200 where configured, user services, cron, Tailscale daemon, and firewall survival.

## Evidence and residuals

Known package-owned setuid/setgid files are counted and sampled as a base-distro residual. User-writable, package-unowned, or nine-lima-local (`/usr/local`, `/opt`) privileged files fail. The suite therefore does not falsely claim that a future Ubuntu package vulnerability is impossible.

Unauthenticated automated proof exercises local output rejection without requesting a real key. A real peer-to-peer proof remains an optional human gate; synthetic privileged network evidence from build provisioning covers the packet-path invariant when no authenticated peer is available.

## Lifecycle

Normal `verify-vm` retains a small mandatory live gate and advertises the full command. `--compromise-test` runs only the focused matrix. A VM must already be finalized; finalization is not weakened or reimplemented here.
