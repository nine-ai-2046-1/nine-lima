# nin-278-cron

Make cron a **template contract** in the hardened VM — `cron` added to
the system-stage apt install list + `systemctl enable --now cron` +
self-verify (`command -v crontab`, `is-active`, `is-enabled`) — and
prove on a disposable VM (`--proxy 9999`) that the **unprivileged guest
user manages their own crontab with plain `crontab` (no sudo)** and a
sample job **actually fires** (install → bounded-poll until the log
line appears → `crontab -r` → removal proven). `verify-vm.sh` §1 gains
2 read-only cron checks (34 → 36); docs record the proven cron-env
nuance: cron does not source `/etc/profile.d/*`, but its **per-job PAM
session** (`/etc/pam.d/cron` → `pam_env.so`) DOES read
`/etc/environment`, so on marker=`present` jobs inherit the 6
marker-driven proxy vars (proven: `env_inherited=200`; forced-direct
and explicit `-x` also 200) — the template still injects NOTHING into
cron and auto-detects nothing (the inherited port comes only from the
existing `--proxy` marker machinery).
