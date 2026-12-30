"""Exercise the Apple scheduling policy without starting a hosted Mac."""
import subprocess
import unittest
from unittest.mock import patch

from apple_builds import BOTH, plan, select


class SchedulingTests(unittest.TestCase):
    def test_unrelated_changes(self):
        for pr in (True, False):
            for path in ("tool/visual/goldens/console-phone.png", ".github/workflows/quality.yml",
                         ".github/workflows/scorecard.yml", ".github/ISSUE_TEMPLATE/bug.yml",
                         "scripts/check-inputs.sh", "scripts/check-advisories.py",
                         "scripts/build-android-packages.sh", "scripts/test-android-packages.sh",
                         "docs/console.md", "README.md", ".github/workflows/handbook.yml",
                         "relay-server/src/main.rs", "test/widget_test.dart", "android/app/a",
                         "linux/CMakeLists.txt", "windows/runner/main.cpp", "web/index.html"):
                with self.subTest(pr=pr, path=path):
                    self.assertEqual(select([path], pr=pr), set())

    def test_apple_specific(self):
        self.assertEqual(select(["ios/Runner/Info.plist", "docs/build.md"], pr=True), {"ios"})
        self.assertEqual(select(["macos/Runner/a", "lib/screens/a.dart"], pr=True), {"macos"})
        self.assertEqual(select(["scripts/build-ios-rust.sh"], pr=False), {"ios"})
        self.assertEqual(select(["scripts/build-desktop-rust.sh"], pr=True), {"macos"})
        self.assertEqual(select(["macos/a", "ios/b"], pr=True), BOTH)

    def test_dart_pr_and_push(self):
        files = ["lib/screens/settings_screen.dart", "lib/widgets/support_report.dart",
                 "test/example.dart", "docs/recovery.md"]
        self.assertEqual(select(files, pr=True), set())
        self.assertEqual(select(files, pr=False), BOTH)

    def test_offline_demo_is_not_the_production_entry_point(self):
        files = ["lib/demo.dart", "lib/demo/admin_screen.dart", "scripts/check-advisories.py"]
        self.assertEqual(select(files, pr=True), set())
        self.assertEqual(select(files, pr=False), BOTH)
        self.assertEqual(select(files + ["ios/Runner/Info.plist"], pr=True), {"ios"})
        for path in ("lib/main.dart", "lib/demo/asset.png", "lib/bridge/api.dart"):
            self.assertEqual(select(files + [path], pr=True), BOTH)

    def test_shared_unknown_and_mixed_changes(self):
        for path in ("lib/bridge/api.dart", "lib/main.dart", "rust-core/src/wsman.rs",
                     "rust-core/Cargo.lock", "pubspec.yaml", "pubspec.lock", "assets/icon.svg",
                     ".github/workflows/build-all.yml", "scripts/apple_builds.py", "new-file"):
            with self.subTest(path=path):
                self.assertEqual(select(["docs/a"] * 350 + [path], pr=True), BOTH)

    @patch("apple_builds.subprocess.check_output")
    def test_release_manual_and_forced_runs(self, diff):
        for event, ref in (("workflow_dispatch", "refs/heads/main"), ("push", "refs/tags/v1"),
                           ("schedule", "refs/heads/main"), ("merge_group", "refs/heads/main")):
            self.assertEqual(plan(event, ref, "a" * 40), BOTH)
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40, True), BOTH)
        diff.assert_not_called()

    @patch("apple_builds.subprocess.check_output")
    def test_missing_history_is_conservative(self, diff):
        for base in ("", "0" * 40, "--invalid"):
            self.assertEqual(plan("push", "refs/heads/main", base), BOTH)
        diff.assert_not_called()
        diff.side_effect = subprocess.CalledProcessError(128, "git")
        with patch("builtins.print") as warning:
            self.assertEqual(plan("push", "refs/heads/main", "a" * 40), BOTH)
            warning.assert_called_once()

    @patch("apple_builds.subprocess.check_output")
    def test_deletions_renames_and_unusual_filenames(self, diff):
        diff.return_value = b"docs/a\nmacos/name\0docs/\xff\0"
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40), set())
        diff.return_value = b"ios/old\0docs/new\0"
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40), {"ios"})
        args = diff.call_args.args[0]
        self.assertIn("--no-renames", args)
        self.assertIn("-z", args)


if __name__ == "__main__":
    unittest.main()
