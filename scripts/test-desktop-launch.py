"""Exercise safety checks without starting a desktop process."""
from pathlib import Path
import runpy
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

probe = runpy.run_path(str(Path(__file__).with_name("check-desktop-launch.py")))


class LaunchTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_no_windows_launch_on_a_personal_machine(self):
        profile = probe["profile"]
        with patch.dict(profile.__globals__, WINDOWS=True), patch.dict("os.environ", {}, clear=True):
            with self.assertRaisesRegex(RuntimeError, "disposable"):
                profile(self.root)

    def test_existing_profile_is_never_reused(self):
        profile = probe["profile"]
        path = self.root / probe["DATABASE"]
        path.write_bytes(b"existing")
        with patch.dict(profile.__globals__, WINDOWS=True), patch.dict(
            "os.environ", GITHUB_ACTIONS="true", RUNNER_ENVIRONMENT="github-hosted"
        ), patch("subprocess.check_output", return_value=str(self.root)):
            with self.assertRaisesRegex(RuntimeError, "fresh profile"):
                profile(self.root)
        self.assertEqual(path.read_bytes(), b"existing")

    def test_missing_and_reset_profiles_cannot_pass(self):
        inspect = probe["inspect_database"]
        path = self.root / probe["DATABASE"]
        with self.assertRaises(sqlite3.OperationalError):
            inspect(path, True)
        self.assertFalse(path.exists())
        db = sqlite3.connect(path)
        db.executescript("CREATE TABLE credentials(device_id); CREATE TABLE app_config(key, value);")
        db.close()
        inspect(path, True)
        with self.assertRaisesRegex(RuntimeError, "survive"):
            inspect(path, False)


if __name__ == "__main__":
    unittest.main()
