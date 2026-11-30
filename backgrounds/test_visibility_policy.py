"""Run the per-output visibility policy tests (qml/validation/test_visibility_policy.cjs)."""

from pathlib import Path
import shutil
import subprocess
import unittest

TEST = Path(__file__).parent / "qml" / "validation" / "test_visibility_policy.cjs"


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class VisibilityPolicyTest(unittest.TestCase):
    def test_policy_fixtures(self):
        result = subprocess.run(["node", str(TEST)], text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, timeout=30)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertRegex(result.stdout, r"VISIBILITY RESULT \d+ passed 0 failed")


if __name__ == "__main__":
    unittest.main()
