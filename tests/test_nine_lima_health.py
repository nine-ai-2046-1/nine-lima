#!/usr/bin/env python3
"""Fixture tests for nine-lima-health + template/contract alignment (NIN-783).

Run: python3 -m unittest tests.test_nine_lima_health -v
No VM needed: health runs against a fixture root via --root.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
HEALTH = ROOT / "scripts" / "nine-lima-health.py"


def make_fixture(base: Path, freshness_hours=1):
    ev = base / "var/lib/nine-lima/evidence"
    ev.mkdir(parents=True)
    (base / "etc/systemd/system").mkdir(parents=True)
    (base / "proc").mkdir(parents=True)
    (base / "var/lib/nine-lima/runtime-finalized").write_text("status=finalized\n")
    (base / "etc/machine-id").write_text("deadbeefcafe\n")
    (base / "etc/systemd/system/nine-lima-tailscale-inbound-only.service").write_text("[Unit]\n")
    captured = datetime.now(timezone.utc) - timedelta(hours=freshness_hours)
    files = {
        "firewall.txt": "policy drop\n",
        "freshness.txt": f"captured_at={captured.strftime('%Y-%m-%dT%H:%M:%SZ')}\n",
    }
    manifest = []
    for name, body in files.items():
        (ev / name).write_text(body)
        manifest.append(f"{hashlib.sha256(body.encode()).hexdigest()}  {name}")
    (ev / "manifest.sha256").write_text("\n".join(manifest) + "\n")
    (base / "proc/mounts").write_text(
        "lima-shared /home/user/lima-shared virtiofs ro,relatime 0 0\n")
    (base / "etc/fstab").write_text(
        "lima-shared /home/user/lima-shared virtiofs ro 0 0\n")
    return base


def run_health(root, *extra):
    p = subprocess.run(
        [sys.executable, str(HEALTH), "--json", "--root", str(root), *extra],
        capture_output=True, text=True, timeout=30)
    return p.returncode, json.loads(p.stdout)


class HealthFixture(unittest.TestCase):
    def test_schema_summary_and_no_secrets(self):
        with tempfile.TemporaryDirectory() as td:
            rc, out = run_health(make_fixture(Path(td)))
            self.assertEqual(out["schema"], "nine-lima-health/1")
            self.assertIn(rc, (0, 13, 14))
            self.assertEqual(out["ok"], out["summary"]["fail"] == 0)
            ids = {c["id"] for c in out["checks"]}
            for want in ("fs.disk", "fs.readonly_mount", "net.nftables",
                         "evidence.manifest", "runtime.finalized",
                         "identity.machine_id", "freshness.age", "time.skew"):
                self.assertIn(want, ids)
            blob = json.dumps(out)
            self.assertNotIn("deadbeefcafe", blob)  # machine-id value never emitted
            by_id = {c["id"]: c for c in out["checks"]}
            self.assertEqual(by_id["evidence.manifest"]["status"], "pass")
            self.assertEqual(by_id["net.nftables"]["status"], "pass")
            self.assertIn("evidence-based", by_id["net.nftables"]["detail"])
            self.assertEqual(by_id["time.skew"]["status"], "skip")

    def test_stale_freshness_warns_not_fails(self):
        with tempfile.TemporaryDirectory() as td:
            _, out = run_health(make_fixture(Path(td), freshness_hours=400))
            by_id = {c["id"]: c for c in out["checks"]}
            self.assertEqual(by_id["freshness.age"]["status"], "warn")
            self.assertGreater(out["freshness_age_hours"], 168)

    def test_tampered_evidence_fails(self):
        with tempfile.TemporaryDirectory() as td:
            root = make_fixture(Path(td))
            (root / "var/lib/nine-lima/evidence/firewall.txt").write_text("tampered\n")
            rc, out = run_health(root)
            by_id = {c["id"]: c for c in out["checks"]}
            self.assertEqual(by_id["evidence.manifest"]["status"], "fail")
            self.assertFalse(out["ok"])
            self.assertEqual(rc, 14)


class Alignment(unittest.TestCase):
    def test_template_health_block_matches_canonical(self):
        tpl = (ROOT / "templates/hardened.yaml").read_text()
        m = re.search(
            r"path: /usr/local/bin/nine-lima-health\n"
            r"    owner: root:root\n    permissions: '0755'\n    content: \|\n"
            r"((?:      .*\n|\n)+?)(?=\n  # --- Stage C)",
            tpl)
        self.assertIsNotNone(m, "health data block not found in template")
        dedented = "\n".join(
            ln[6:] if ln.startswith("      ") else ln
            for ln in m.group(1).rstrip("\n").split("\n")) + "\n"
        self.assertEqual(dedented, HEALTH.read_text())

    def test_contract_and_skill_flags(self):
        contract = json.loads((ROOT / "agents/lima-cli/contract.json").read_text())
        self.assertEqual(contract["schema"], "lima-cli/1")
        implemented = {v["verb"] for v in contract["verbs"] if v.get("implemented")}
        self.assertEqual(implemented, {"doctor", "schema", "list", "status",
                                       "logs", "health", "wait-ready",
                                       "clone-vm", "pull", "destroy"})
        codes = [e["code"] for e in contract["exit_codes"]]
        self.assertEqual(codes, [0, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14])
        skill = (ROOT / "agents/lima-cli/SKILL.md").read_text()
        # Every batch-1 flag the skill teaches must exist in the contract.
        known = {f["flag"] for f in contract["global_flags"]}
        for v in contract["verbs"]:
            if v.get("implemented"):
                known.update(v.get("flags", []))
        for flag in ("--json", "--health", "--timeout", "--interval",
                     "--stage", "--lines"):
            if flag in skill:
                self.assertIn(flag, known)
        self.assertIn("health PASS", skill)
        self.assertIn("verify", skill)


if __name__ == "__main__":
    unittest.main()
