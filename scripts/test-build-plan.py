"""Exercise build scheduling without starting hosted runners."""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from build_plan import ALL, DESKTOP, plan, select


class SchedulingTests(unittest.TestCase):
    def test_unrelated_changes(self):
        for path in (
                "tool/visual/goldens/console-phone.png",
                ".github/workflows/quality.yml",
                ".github/workflows/scorecard.yml",
                ".github/workflows/codeql.yml",
                ".github/workflows/handbook.yml",
                ".github/ISSUE_TEMPLATE/bug.yml",
                ".github/pull_request_template.md",
                "scripts/check-inputs.sh", "scripts/check-advisories.py",
                "scripts/test-android-packages.sh",
                "docs/console.md", "README.md", "LICENSE", "book.toml",
                "test/widget_test.dart",
                "rust-core/tests/amtsim.rs", "theme/handbook.css",
                "web/index.html"):
            with self.subTest(path=path):
                self.assertEqual(select([path]), set())

    def test_single_platform_changes(self):
        cases = {
            "android/app/build.gradle.kts": {"android"},
            "ios/Runner/Info.plist": {"ios"},
            "macos/Runner/AppDelegate.swift": {"macos"},
            "linux/CMakeLists.txt": {"linux"},
            "windows/runner/main.cpp": {"windows"},
            "relay-server/src/main.rs": {"relay"},
            "packaging/windows.iss": {"windows"},
            "scripts/build-android-rust.sh": {"android"},
            "scripts/build-android-packages.sh": {"android"},
            "scripts/build-ios-rust.sh": {"ios"},
            "scripts/preview-deb.sh": {"linux"},
            "scripts/preview-dmg.sh": {"macos"},
            "scripts/test-portable.sh": {"linux"},
            "scripts/test-installer.ps1": {"windows"},
            "scripts/check-packaged-sqlite.py": {"linux", "windows"},
        }
        for path, expected in cases.items():
            with self.subTest(path=path):
                self.assertEqual(select([path]), expected)
        self.assertEqual(select(["scripts/build-desktop-rust.sh"]), DESKTOP)

    def test_platform_changes_combine(self):
        self.assertEqual(select(["macos/a", "ios/b", "docs/build.md"]),
                         {"macos", "ios"})
        self.assertEqual(select(["android/a", "linux/CMakeLists.txt"]),
                         {"android", "linux"})

    def test_dart_ui_changes_use_non_apple_builds(self):
        files = ["lib/screens/settings_screen.dart",
                 "lib/widgets/support_report.dart",
                 "lib/models/device.dart", "lib/providers/device_provider.dart",
                 "lib/services/recovery.dart", "lib/utils/theme.dart",
                 "test/example.dart", "docs/recovery.md"]
        self.assertEqual(select(files), {"linux", "windows", "android"})
        self.assertEqual(select(["lib/screens/asset.png"]), ALL)

    def test_offline_demo_is_not_the_production_entry_point(self):
        files = ["lib/demo.dart", "lib/demo/admin_screen.dart",
                 "scripts/check-advisories.py"]
        self.assertEqual(select(files), set())
        self.assertEqual(select(files + ["ios/Runner/Info.plist"]), {"ios"})
        for path in ("lib/main.dart", "lib/demo/asset.png", "lib/bridge/api.dart"):
            with self.subTest(path=path):
                self.assertEqual(select(files + [path]), ALL)

    def test_shared_unknown_and_mixed_changes(self):
        for path in (
                "lib/bridge/api.dart", "lib/main.dart", "lib/new_feature.dart",
                "rust-core/src/wsman.rs", "rust-core/Cargo.toml",
                "rust-core/Cargo.lock", "pubspec.yaml", "pubspec.lock",
                "flutter_rust_bridge.yaml", "assets/amt-manager.svg",
                ".github/workflows/build-all.yml", "scripts/build_plan.py",
                "scripts/test-build-plan.py", "scripts/build-record.py",
                "scripts/verify-release.py", "scripts/new-script.sh",
                "new-file", ".metadata"):
            with self.subTest(path=path):
                self.assertEqual(select(["docs/a"] * 350 + [path]), ALL)

    @patch("build_plan.subprocess.check_output")
    def test_full_matrix_events_never_gate(self, diff):
        for event, ref in (
                ("push", "refs/heads/main"),
                ("push", "refs/heads/develop"),
                ("push", "refs/tags/v1"),
                ("schedule", "refs/heads/main"),
                ("workflow_dispatch", "refs/heads/main"),
                ("workflow_dispatch", "refs/tags/v1"),
                ("merge_group", "refs/heads/main")):
            with self.subTest(event=event, ref=ref):
                self.assertEqual(plan(event, ref, "a" * 40), ALL)
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40, True),
                         ALL)
        diff.assert_not_called()

    @patch("build_plan.subprocess.check_output")
    def test_pull_request_gates_by_changed_paths(self, diff):
        diff.return_value = b"docs/a\0macos/name\0"
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40),
                         {"macos"})
        args = diff.call_args.args[0]
        self.assertIn("--no-renames", args)
        self.assertIn("--no-ext-diff", args)
        self.assertIn("-z", args)

    @patch("build_plan.subprocess.check_output")
    def test_missing_history_is_conservative(self, diff):
        for base in ("", "0" * 40, "--invalid"):
            with self.subTest(base=base):
                self.assertEqual(plan("pull_request", "refs/pull/1/merge", base),
                                 ALL)
        diff.assert_not_called()
        diff.side_effect = subprocess.CalledProcessError(128, "git")
        with patch("builtins.print") as warning:
            self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40),
                             ALL)
            warning.assert_called_once()

    @patch("build_plan.subprocess.check_output")
    def test_deletions_renames_and_unusual_filenames(self, diff):
        diff.return_value = b"docs/a\0macos/name\0docs/\xff\0"
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40),
                         {"macos"})
        diff.return_value = b"ios/old\0docs/new\0"
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40),
                         {"ios"})
        diff.return_value = b""
        self.assertEqual(plan("pull_request", "refs/pull/1/merge", "a" * 40),
                         set())

    def test_outputs_include_every_job(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "github-output"
            env = os.environ.copy()
            env.update({
                "GITHUB_EVENT_NAME": "workflow_dispatch",
                "GITHUB_REF": "refs/heads/main",
                "GITHUB_OUTPUT": str(output),
            })
            subprocess.run(
                ["python3", "-B", str(Path(__file__).with_name("build_plan.py"))],
                check=True, env=env, stdout=subprocess.DEVNULL)
            lines = set(output.read_text(encoding="utf-8").splitlines())
        self.assertEqual(lines, {f"{name}=true" for name in ALL})


if __name__ == "__main__":
    unittest.main()
