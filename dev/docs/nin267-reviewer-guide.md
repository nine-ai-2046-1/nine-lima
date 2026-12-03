# NIN-267 assumed-compromise reviewer guide

NIN-267 is meaningful only after NIN-268 has finalized a newly created VM. The
normal verification command includes a small mandatory quick gate; the complete
adversarial matrix is a first-class mode:

```bash
lima-cli create-vm nin267-proof --proxy 9999
lima-cli verify-vm nin267-proof
lima-cli verify-vm nin267-proof --compromise-test
lima-cli start-vm nin267-proof --proxy 9999
lima-cli verify-vm nin267-proof --compromise-test
limactl stop nin267-proof
limactl delete nin267-proof
```

The compromise command creates two bounded fixtures on the host: one sentinel
outside the Lima share and one known probe in `~/lima-shared`. It streams
`scripts/compromise-guest.sh` into the VM as the finalized ordinary runtime user,
never asks for sudo, reports each behavior as `PASS`, `FAIL`, or `SKIP`, restores
an existing user crontab byte-for-byte, and removes its temporary files. Exit zero
requires exactly zero failed vectors. The final line is `RESULT: <n> passed,
0 failed, <s> skipped` on a passing run.

## Matrix

The live suite covers:

- identity/group posture, `sudo`, `su`, root key paths, package baseline for
  setuid/setgid/capability files, polkit, writable privileged programs and units;
- read-only share create/append/delete/rename/symlink attacks, host sentinel
  invisibility, path traversal, agent/X11 forwarding, extra host mounts;
- direct public egress plus blocked gateway, RFC1918, metadata, link-local and
  Tailscale CGNAT destinations;
- forced proxy SSRF against host loopback and private destinations, direct
  host-loopback bypass, and loopback-only host listener confirmation;
- environment, HOME, process and systemd-user-manager secret indicators;
- inability to alter root security controls, evidence, system units, firewall
  scripts, APT templates and root/system cron;
- explicitly allowed user cron execution followed by restoration;
- surviving OpenCode `401/401/200`, proxy/direct egress, cron, Tailscale daemon
  and firewall services.

A package-owned base-distro setuid/setgid file is reported as an explicit
Ubuntu-package baseline, not silently accepted as a nine-lima introduction.
The suite fails user-writable, package-unowned, `/usr/local` and `/opt`
privileged paths. This is concrete known-vector evidence, not a perpetual claim
that every package CVE is impossible.

## Optional human real-tailnet proof

No real key is needed for automated NIN-267 proof. An unauthenticated VM still
proves the local reject rules and daemon/runtime survival; the build-time
synthetic proof supplies the privileged packet-path control evidence. Real peer
reachability is already covered by the NIN-369 review evidence.

If a reviewer wants to repeat the optional tailnet check, use two authorized
machines:

1. Start a test listener on the peer's Tailscale address.
2. From the VM, confirm a NEW direct request to the peer fails with timeout,
   refusal, or unreachable.
3. From the peer, confirm an allowed Tailscale-initiated connection to an
   explicit VM test service succeeds (inbound replies remain allowed).
4. Stop both temporary services and revoke any one-time key.

Never place a real Tailscale key, OpenCode password, or peer address in a
repository file or Linear comment.

## Recorded implementation proof (2026-12-03)

A fresh `nin267-proof` VM was created from the NIN-268-finalized `lima268/267`
baseline with explicit proxy port 9999 and configured test-only OpenCode
credentials. The normal verifier completed with `RESULT: 101 passed, 0 failed`.
The compromise verifier completed with
`RESULT: 116 passed, 0 failed, 0 skipped`.

The same VM was then restarted with `lima-cli start-vm nin267-proof --proxy
9999`, which reran root provisioning and the finalizer. Post-reboot proof again
completed with `RESULT: 101 passed, 0 failed` and
`RESULT: 116 passed, 0 failed, 0 skipped`.

Evidence covered live denial of sudo/su, host-share mutation, host sentinel
access, private/LAN/metadata/Tailscale peer output, host-loopback and proxy SSRF,
foreign agent/secret exposure, privileged control mutation, root/system
persistence, and service survival. The attack suite also proved unprivileged
cron execution and restored the original crontab. Base-distro setuid/setgid
paths were audited as package-owned Ubuntu residuals and were not claimed to be
universally vulnerability-free. The disposable VM and fixtures were removed.
No real Tailscale key was requested or used; the backend remained unauthenticated
and the synthetic/build-time ingress proof plus live reject policy were used.
