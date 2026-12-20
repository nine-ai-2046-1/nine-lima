#!/usr/bin/env python3
"""nine-lima-health — guest-side, read-only, no-sudo health check (NIN-783).

Answers "is this VM usable right now" in 2-5s with stable JSON
(schema nine-lima-health/1). It is NOT the security gate: verify-vm
(host side, minute-scale) remains authoritative for the security
boundary. health PASS != security verification passed.

Canonical source: scripts/nine-lima-health.py. The hardened template
embeds an identical copy at /usr/local/bin/nine-lima-health via a
mode: data provision block (a test asserts the two stay in sync).
Output is allowlisted: no secrets, no machine-id value, no Tailscale
IP, no OpenCode port/password.
"""
import argparse
import hashlib
import json
import os
import shutil
import socket
import subprocess
import sys
import time
from datetime import datetime, timezone

SCHEMA = "nine-lima-health/1"
VERSION = "1.0.0"


def detail(text):
    return str(text).replace("\n", " ")[:96]


def run(argv, timeout=2):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        return p.returncode, (p.stdout or "").strip(), (p.stderr or "").strip()
    except Exception as exc:  # missing binary, timeout, ...
        return None, "", detail(exc)


class Health:
    def __init__(self, root=""):
        self.root = root.rstrip("/")
        self.checks = []

    def path(self, p):
        return self.root + p if self.root else p

    def add(self, cid, status, det=None):
        c = {"id": cid, "status": status}
        if det:
            c["detail"] = detail(det)
        self.checks.append(c)

    # --- individual checks -------------------------------------------------
    def toolchain(self):
        core = ["node", "python3", "git"]
        optional = ["gh", "rustc", "cargo", "opencode"]
        for tool in core + optional:
            exe = shutil.which(tool)
            if not exe:
                self.add(f"toolchain.{tool}",
                         "fail" if tool in core else "warn", "not found")
                continue
            rc, out, _ = run([exe, "--version"])
            ver = out.splitlines()[0] if out else ""
            self.add(f"toolchain.{tool}", "pass" if rc == 0 else "warn",
                     ver or exe)

    def disk(self):
        try:
            u = shutil.disk_usage(self.path("/") or "/")
            free_pct = 100.0 * u.free / u.total if u.total else 0
            gib = u.free / (1024 ** 3)
            if free_pct < 5 or gib < 1:
                st = "fail"
            elif free_pct < 10 or gib < 2:
                st = "warn"
            else:
                st = "pass"
            self.add("fs.disk", st, f"{gib:.1f}GiB free ({free_pct:.0f}%)")
        except Exception as exc:
            self.add("fs.disk", "warn", exc)

    def readonly_mount(self):
        mounts = self.path("/proc/mounts")
        try:
            with open(mounts) as fh:
                for line in fh:
                    parts = line.split()
                    if len(parts) >= 4 and parts[2] == "virtiofs" \
                            and "lima-shared" in parts[1]:
                        opts = parts[3].split(",")
                        self.add("fs.readonly_mount",
                                 "pass" if "ro" in opts else "fail",
                                 f"{parts[1]} {parts[3]}")
                        return
            self.add("fs.readonly_mount", "warn", "lima-shared mount not found")
        except Exception as exc:
            self.add("fs.readonly_mount", "warn", exc)

    def nftables(self):
        # Evidence-based only: live `nft list` is not assumed runnable
        # without sudo. Live rule verification stays with verify-vm.
        fw = self.path("/var/lib/nine-lima/evidence/firewall.txt")
        svc_file = self.path(
            "/etc/systemd/system/nine-lima-tailscale-inbound-only.service")
        if os.path.isfile(fw) and os.path.isfile(svc_file):
            self.add("net.nftables", "pass",
                     "evidence-based, not live (firewall.txt + service present)")
        else:
            self.add("net.nftables", "fail",
                     "evidence-based, not live (firewall evidence missing)")

    def tailscaled(self):
        rc, out, _ = run(["systemctl", "is-active", "tailscaled"])
        if rc is None:
            self.add("svc.tailscaled", "warn", "systemctl unavailable")
            return
        if out != "active":
            self.add("svc.tailscaled", "warn", f"tailscaled {out or 'unknown'}")
            return
        rc2, out2, _ = run(["tailscale", "status", "--json"])
        state = ""
        if rc2 == 0 and out2:
            try:
                state = json.loads(out2).get("BackendState", "")
            except Exception:
                state = ""
        if state == "NeedsLogin":
            self.add("svc.tailscaled", "warn", "active, NeedsLogin")
        elif state:
            self.add("svc.tailscaled", "pass", f"active, {state}")
        else:
            self.add("svc.tailscaled", "pass", "active")

    def opencode(self):
        # Skip marker on the read-only lima-shared mount (NIN-530).
        host = socket.gethostname()
        name = host[5:] if host.startswith("lima-") else host
        shared = None
        try:
            with open(self.path("/etc/fstab")) as fh:
                for line in fh:
                    parts = line.split()
                    if len(parts) >= 3 and parts[2] == "virtiofs" \
                            and "lima-shared" in parts[1]:
                        shared = parts[1]
                        break
        except Exception:
            pass
        if shared and os.path.isfile(
                os.path.join(self.root + shared if self.root else shared,
                             ".instances", f"{name}.skip-opencode")):
            self.add("svc.opencode", "skip", "skipped by marker")
            return
        rc, out, _ = run(["systemctl", "--user", "is-active",
                          "nine-lima-opencode-backend.service"])
        if rc is None:
            self.add("svc.opencode", "warn", "systemctl unavailable")
        elif out == "active":
            self.add("svc.opencode", "pass", "backend active")
        elif out in ("inactive", "failed"):
            self.add("svc.opencode", "warn",
                     f"backend {out} (not configured or stopped)")
        else:
            self.add("svc.opencode", "warn", f"backend {out or 'unknown'}")

    def evidence(self):
        ev = self.path("/var/lib/nine-lima/evidence")
        manifest = os.path.join(ev, "manifest.sha256")
        if not os.path.isfile(manifest):
            self.add("evidence.manifest", "fail", "manifest missing")
            return
        try:
            with open(manifest) as fh:
                lines = [ln.split() for ln in fh if ln.strip()]
            for parts in lines:
                if len(parts) < 2:
                    continue
                want, fname = parts[0], parts[-1].lstrip("*")
                fpath = os.path.join(ev, os.path.basename(fname))
                h = hashlib.sha256()
                with open(fpath, "rb") as fh2:
                    for chunk in iter(lambda: fh2.read(65536), b""):
                        h.update(chunk)
                if h.hexdigest() != want:
                    self.add("evidence.manifest", "fail",
                             f"hash mismatch: {os.path.basename(fname)}")
                    return
            self.add("evidence.manifest", "pass", f"{len(lines)} files verified")
        except Exception as exc:
            self.add("evidence.manifest", "fail", exc)

    def finalized(self):
        marker = self.path("/var/lib/nine-lima/runtime-finalized")
        try:
            with open(marker) as fh:
                body = fh.read()
            if "status=finalized" in body:
                self.add("runtime.finalized", "pass")
            else:
                self.add("runtime.finalized", "fail", "marker not finalized")
        except Exception:
            self.add("runtime.finalized", "fail", "marker missing")

    def machine_id(self):
        p = self.path("/etc/machine-id")
        try:
            present = os.path.getsize(p) > 0
        except Exception:
            present = False
        # Existence only — never emit the value.
        self.add("identity.machine_id", "pass" if present else "fail",
                 "present" if present else "missing")

    def freshness(self):
        p = self.path("/var/lib/nine-lima/evidence/freshness.txt")
        captured = None
        try:
            with open(p) as fh:
                for line in fh:
                    if line.startswith("captured_at="):
                        captured = line.strip().split("=", 1)[1]
                        break
        except Exception:
            pass
        if not captured:
            self.add("freshness.age", "warn", "no freshness evidence")
            return None
        try:
            ts = datetime.strptime(captured, "%Y-%m-%dT%H:%M:%SZ").replace(
                tzinfo=timezone.utc).timestamp()
            age_h = max(0.0, (time.time() - ts) / 3600.0)
            self.add("freshness.age", "warn" if age_h > 168 else "pass",
                     f"{age_h:.0f}h")
            return round(age_h, 1)
        except Exception as exc:
            self.add("freshness.age", "warn", exc)
            return None

    def time_skew(self, host_epoch):
        if host_epoch is None:
            self.add("time.skew", "skip", "no host epoch supplied")
            return
        skew = abs(time.time() - host_epoch)
        self.add("time.skew", "warn" if skew > 120 else "pass",
                 f"{skew:.0f}s")

    def collect(self, vm, host_epoch):
        self.toolchain()
        self.disk()
        self.readonly_mount()
        self.nftables()
        self.tailscaled()
        self.opencode()
        self.evidence()
        self.finalized()
        self.machine_id()
        age = self.freshness()
        self.time_skew(host_epoch)
        summary = {"pass": 0, "warn": 0, "fail": 0, "skip": 0}
        for c in self.checks:
            summary[c["status"]] += 1
        return {
            "schema": SCHEMA,
            "version": VERSION,
            "ok": summary["fail"] == 0,
            "vm": vm,
            "checked_at": datetime.now(timezone.utc).strftime(
                "%Y-%m-%dT%H:%M:%SZ"),
            "checks": self.checks,
            "summary": summary,
            "freshness_age_hours": age,
        }


def main(argv=None):
    ap = argparse.ArgumentParser(prog="nine-lima-health")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--host-epoch", type=float, default=None)
    ap.add_argument("--root", default=os.environ.get("NINE_LIMA_HEALTH_ROOT", ""),
                    help="fixture root prefix (tests only)")
    args = ap.parse_args(argv)
    host = socket.gethostname()
    vm = host[5:] if host.startswith("lima-") else host
    result = Health(args.root).collect(vm, args.host_epoch)
    if args.json:
        print(json.dumps(result, separators=(",", ":")))
    else:
        for c in result["checks"]:
            print(f"{c['status']:4} {c['id']}"
                  + (f" — {c['detail']}" if "detail" in c else ""))
        s = result["summary"]
        print(f"summary pass={s['pass']} warn={s['warn']} "
              f"fail={s['fail']} skip={s['skip']}")
    if result["summary"]["fail"]:
        return 14
    if result["summary"]["warn"]:
        return 13
    return 0


if __name__ == "__main__":
    sys.exit(main())
