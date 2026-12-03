# Design: nin-269-freshness

## Policy

1. **Build time:** after marker-driven proxy convergence, refresh signed repositories and run `apt-get dist-upgrade`. Provisioning fails on any APT failure, any package hold, or any candidate still shown by `apt-get -s dist-upgrade`.
2. **Ongoing APT:** `unattended-upgrades` installs only Ubuntu security/ESM security pockets daily. Ordinary release updates, automatic package removal, downgrade/holds, and automatic reboot are not configured.
3. **Non-APT software:** global npm packages and cloned source tools are refreshed by the existing build/provision path. There is no background npm updater. Recreate/re-provision from the current branch before relying on a stale VM, then run freshness verification.
4. **Reboots:** the verifier reports `/var/run/reboot-required`. Operators schedule and perform a controlled restart; unattended-upgrades never reboots automatically (D-004/D-010).

## Verification

Freshness verification is read-only for package state: it does not run `apt-get update`, `upgrade`, or `install`. It checks package-index age, held packages, all-candidate and security-repository pending state, security-only unattended configuration/timers, a dry run, reboot-required state, installed OpenCode versus npm's current `latest` dist-tag, and functional tool versions/commits.

These checks establish only the repositories' point-in-time view. They cannot prove absence of unpublished or not-yet-advisory-assigned vulnerabilities, and “0 pending” means no currently advertised candidate—not permanent zero CVEs. Network or registry failure is reported rather than converted to success.

## Integrity and scope

No package version is pinned or marked held. APT continues to authenticate repository metadata and payloads with existing keys; Tailscale and GH retain their existing signed-APT sources. The change does not alter network routing, proxy scope, guest exposure, or live VM state during verification.
