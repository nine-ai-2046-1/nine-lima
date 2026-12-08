# Design: nin-268-no-runtime-root

## Lifecycle and ready gate

1. Lima `data` stages install root-owned build helpers and policies.
2. The `system` stage converges proxy configuration, packages, services, OpenCode npm tooling, firewall policy, and freshness while running as root.
3. `nine-lima-build-evidence` captures safe, non-secret public-read evidence in `/var/lib/nine-lima/evidence`, atomically copies root-owned mode-0444 files, and writes a SHA-256 manifest.
4. On a NEW VM, create-vm performs any Tailscale key handoff and OpenCode user configuration, refreshes privileged evidence, runs pre-finalize verification, and invokes the finalizer.
5. The finalizer is the last privileged operation. It revokes groups/grants, locks root, disables SSH root login, validates the result, and writes `/var/lib/nine-lima/runtime-finalized` as root-owned mode 0444.
6. create-vm prints Ready only after unprivileged post-finalize verification succeeds.

A previously finalized VM carries the marker across stops. Every later Lima root provision refreshes evidence and, because the marker exists, invokes the idempotent finalizer again at the end. Lima's provision context is independent from the runtime user's authorization.

## Authorization removal

Root scripts resolve the interactive runtime user dynamically via `/usr/local/sbin/nine-lima-runtime-user` (`LIMA_CIDATA_USER` from `/mnt/lima-cidata/cidata.env`, falling back to `getent passwd` non-root UID >= 500, != 65534 with `/home/` and a valid login shell; rejecting empty or `root`). The finalizer removes `$RUNTIME_USER` from `sudo`, `admin`, and `wheel`, strips all non-root `NOPASSWD` sudoers rules, direct rules for `$RUNTIME_USER`, and non-root user rules in cloud-init/lima drop-ins while preserving `%admin`/`%sudo`/`root`/`Defaults`/`@include`, and validates syntax with `visudo -c`. Before writing `/var/lib/nine-lima/runtime-finalized`, it runs behavioral negative checks as `$RUNTIME_USER` (`runuser -u "$RUNTIME_USER" -- sudo -n true`, `sudo -n -l`, and `sudo -n id`) and fails closed if any succeeds. Both `pre-finalizer.txt` and `runtime-finalized` record `runtime_user=$RUNTIME_USER`, and `verify-vm.sh` / `compromise-guest.sh` assert it equals `id -un`.

In addition, `nine-lima-proxy-converge` strips any Lima `07-etc-environment.sh` proxy lines (`http_proxy`, `https_proxy`, `no_proxy` and uppercase/ftp/all variants) outside `#NIN273-PROXY-START..END` from `/etc/environment` on every boot before converging `systemd --user` with `daemon-reload`.

Root is locked with `passwd -l`. An early `/etc/ssh/sshd_config.d/00-nine-lima-root-login.conf` sets `PermitRootLogin no`, and `sshd -t`/effective `sshd -T` checks enforce it.

The finalizer is mode 0700 root-owned. It is not a service, socket, setuid program, or generic command wrapper. create-vm's explicit `new_vm_pre_finalize_sudo` function is the sole host bootstrap and rejects existing or already-finalized VMs.

## Evidence versus live checks

Privileged evidence contains no bearer secrets or passwords:

- policy state and `/etc/os-release` hash;
- APT candidate/hold and unattended dry-run results;
- installed/latest OpenCode versions;
- complete nftables table output;
- active/enabled service states and Tailscale backend state;
- synthetic network-namespace ingress proof;
- pre-finalizer group, sudoers, root, and SSH posture.

A public manifest is hashed and files/directories are root-owned and non-writable. `verify-vm` validates the hashes and current OS release, then performs ordinary unprivileged tool/service, network, filesystem, proxy, and OpenCode behavior checks. It never asks the guest for escalation.

## Runtime lifecycle

`start-vm` always stops a running VM before changing the global marker or instance port configuration. `limactl start` then runs root provisioning and the finalizer, and user-side `sync-env` verifies/bounces only its own ControlMaster and systemd user manager. A stale user manager that cannot be corrected without privilege fails with a restart instruction rather than restarting `user@.service` as root.

A VM lacking finalization evidence is a legacy image. Verification fails clearly; start/create do not grant a runtime privilege exception for it.

## Tailscale secret boundary

On a brand-new VM (`VM_EXISTS=0`), `create-vm` streams the Tailscale auth key over stdin before finalization to `/usr/local/sbin/nine-lima-tailscale-auth`. On an existing finalized VM, `lima-cli tailscale auth-key`, `start-vm`, and `create-vm` reboot into Lima root provisioning using a single-use 256-bit random token whose `SHA256(token)` alone is placed transiently in `lima.yaml` (and stripped immediately after `limactl start`). During `mode: system` (before `/run/lima-boot-done` and finalization), `/usr/local/sbin/nine-lima-tailscale-handoff` opens `/run/nine-lima-ts-handoff.sock` for at most 45s, verifies `hmac.compare_digest(sha256(token), expected)`, immediately closes and unlinks the socket, invokes `nine-lima-tailscale-auth --boot-handoff`, and always proceeds to `nine-lima-build-evidence` and `nine-lima-runtime-finalizer`. Interactive login (`lima-cli tailscale login`) similarly uses a one-shot non-secret `NINE_LIMA_TS_ACTION=login` boot param to launch a bounded 10m root transient unit without ever granting `--operator` or runtime `sudo` inside the guest.

## Trade-offs

Build verification evidence is point-in-time rather than a perpetual claim. Runtime live canaries retain immediate behavior proof, while package/firewall structural facts intentionally survive only as authenticated-by-ownership evidence from the last provisioning pass. Restarting is intentionally heavier than a live converge because the security boundary forbids a general privileged runtime path.
