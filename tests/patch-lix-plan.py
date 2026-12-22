"""Exercise the image build's plan patcher on disposable installer plans."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


PATCHER = Path(__file__).resolve().parents[1] / "images/builder/patch-lix-plan.py"


class PlanTest(unittest.TestCase):
    """Check the installer contract without running an installation."""

    def test_patch(self):
        """Update the profile step while preserving unrelated actions."""
        action = {"action_name": "configure_nix", "setup_default_profile": {"state": "Pending"}}
        plan = {"actions": [{"action": action}, {"action": {"action_name": "other"}}]}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "plan.json"
            path.write_text(json.dumps(plan), encoding="utf-8")
            subprocess.run([sys.executable, PATCHER, path], check=True)
            action["setup_default_profile"]["state"] = "Completed"
            self.assertEqual(json.loads(path.read_text(encoding="utf-8")), plan)

    def test_missing_step(self):
        """Reject an unexpected plan without modifying it."""
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "plan.json"
            path.write_text("{}", encoding="utf-8")
            result = subprocess.run([sys.executable, PATCHER, path], capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(b"setup_default_profile", result.stderr)
            self.assertEqual(path.read_text(encoding="utf-8"), "{}")


if __name__ == "__main__":
    unittest.main()
