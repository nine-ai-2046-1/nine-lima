#!/usr/bin/env python3
"""Static gate tests for the NIN-782 clone reauth narrow door.

Run: python3 -m unittest tests.test_clone_reauth_template -v
No VM: asserts the template keeps the approved gate shape — param
default closed, marker+param double condition, NeedsLogin/Stopped only,
Running refused, logout before pending, one-shot consumed marker, and
the general finalized-VM refusal unchanged. Real state transitions are
Mac-only verification (not claimed here).
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TEMPLATE = (ROOT / "templates" / "hardened.yaml").read_text()


class CloneReauthGate(unittest.TestCase):
    def test_param_default_closed(self):
        self.assertRegex(TEMPLATE, r'param:\s*\n\s+nine_clone_reauth: "false"')

    def test_stage_c_double_condition_and_states(self):
        self.assertIn('PARAM_NINE_CLONE_REAUTH:-false}" = "true"', TEMPLATE)
        self.assertIn(".instances/$VM_NAME.clone-source", TEMPLATE)
        self.assertIn("without clone-source marker; refusing reauth", TEMPLATE)
        self.assertIn("clone-reauth-consumed", TEMPLATE)
        self.assertIn("clone-reauth-pending", TEMPLATE)
        # Running refuses; Stopped logs out; NeedsLogin needs no logout.
        self.assertIn("reauth refused while Tailscale Running", TEMPLATE)
        self.assertRegex(TEMPLATE, r"Stopped\)\s*\n\s+tailscale logout")
        self.assertIn("already NeedsLogin", TEMPLATE)
        # Logout happens before pending is recorded.
        self.assertLess(
            TEMPLATE.index("tailscale logout"),
            TEMPLATE.index(": > /var/lib/nine-lima/clone-reauth-pending"),
        )

    def test_helper_reauth_mode(self):
        self.assertIn('"${1:-}" = "--reauth"', TEMPLATE)
        self.assertIn("reauth refused (no clone first-boot pending state)", TEMPLATE)
        self.assertIn("NeedsLogin|Stopped)", TEMPLATE)
        self.assertIn("only NeedsLogin/Stopped", TEMPLATE)
        # Key still stdin -> /run file -> file: ; never argv.
        self.assertIn('tailscale up --auth-key="file:$KEY_FILE"', TEMPLATE)
        self.assertNotRegex(TEMPLATE, r"--auth-key=\"?\$[A-Z_]*KEY\"?\s")
        # no-public reconciliation still runs after up; pending cleared.
        self.assertIn("nine-lima-tailscale-no-public", TEMPLATE)
        self.assertIn("rm -f /var/lib/nine-lima/clone-reauth-pending", TEMPLATE)

    def test_general_finalized_refusal_unchanged(self):
        self.assertIn(
            "finalized VM refuses Tailscale key injection", TEMPLATE
        )
        # No funnel/serve reopening anywhere in the reauth additions.
        reauth_sections = "\n".join(
            line for line in TEMPLATE.splitlines() if "NIN-782" in line
        )
        self.assertNotIn("funnel", reauth_sections)
        self.assertNotIn("serve", reauth_sections)


if __name__ == "__main__":
    unittest.main()
