"""Use a synthetic repository. Never modify the contributor's checkout."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().with_name("check-integration.py")


class IntegrationTests(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.repo, text=True).strip()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        self.git("init", "-q", "-b", "base")
        self.git("config", "user.name", "Test")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "commit.gpgsign", "false")
        self.git("commit", "-qm", "base", "--allow-empty")
        for name, filename in [("left", "first"), ("right", "second"), ("third", "first")]:
            self.git("switch", "-qc", name, "base")
            (self.repo / filename).write_text(name)
            self.git("add", filename)
            self.git("commit", "-qm", name)
        (self.repo / "first").write_text("uncommitted")
        self.git("add", "first")
        (self.repo / "first").write_text("further changes")

    def run_check(self, code, *refs):
        def snapshot():
            return (self.git("show-ref", "--head"), self.git("diff"), self.git("diff", "--cached"),
                    self.git("count-objects"))
        before = snapshot()
        result = subprocess.run([sys.executable, SCRIPT, "base", *refs], cwd=self.repo,
                                capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertEqual(before, snapshot())
        return result.stdout

    def test_clean_in_both_orders(self):
        self.assertIn("Same tree", self.run_check(0, "left", "right"))

    def test_conflict_names_both_heads_and_file(self):
        self.assertIn("Conflict left + third 'first'", self.run_check(1, "left", "right", "third"))

    def test_duplicate_and_unknown_refs_are_errors(self):
        self.run_check(2, "left", "left")
        self.run_check(2, "missing")


if __name__ == "__main__":
    unittest.main()
