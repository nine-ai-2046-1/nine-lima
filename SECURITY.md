# Security Policy

## Reporting a vulnerability

Open a private security advisory on this repository (Security → Report a vulnerability) instead
of a public issue. Include: affected version/tag, the check ID that should have caught it, a
minimal reproduction, and the impact on the **host** (guest-only impact is lower severity by
design, because the guest is assumed compromisable).

Do not include real credentials, home paths, LAN addresses, or host identifiers in the report
or in any screenshot.

## Threat model in one paragraph

The guest is untrusted. The host is the asset. Isolation is provided by Apple's
Virtualization.framework (`vz`), a single read-only virtiofs mount, outbound-only user-mode
NAT, no host loopback, no bridged network, and SSH bound to `127.0.0.1`. A vulnerability is
anything that lets guest code read or write host data outside `~/lima-shared`, reach host
loopback services while `hostLoopback: false`, receive inbound connections from the LAN, or
silently make `verify-vm.sh` report success when the boundary is broken.

## In scope

- `templates/hardened.yaml`, all `scripts/`, `skills/nine-lima/`, `tests/`.
- Template drift, check bypass, provenance forgery.
- Supply-chain issues in the pinned downloads (Lima tarball, free-tts skill).
- Documentation that promises a control the code does not implement.

## Out of scope

- Vulnerabilities in Lima, Ubuntu, macOS or the hypervisor itself — report upstream, but tell
  us if the default configuration makes them reachable.
- Anything requiring the user to approve an unlock and then complaining that the unlock is
  unlocked.
- Guest-internal compromise with no host impact (expected; rebuild the VM).

## Supported versions

`main` and the latest release tag. Older tags are not patched; rebuild the VM instead.

## Release gate

No public release (tag, announcement, or making the repo public) until
`security/2026-11-29-audit.en.md` checklist is green, or every red item has an owner and a date.
