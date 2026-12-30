from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from types import SimpleNamespace
from zipfile import ZipFile

from release_identity import android, check_android, ios, version


class Identity(unittest.TestCase):
    def test_tag_must_match_both_crates_and_flutter(self):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "pubspec.yaml").write_text("version: 1.2.3+42\n")
            for crate in ("rust-core", "relay-server"):
                (root / crate).mkdir()
                path = root / crate / "Cargo.toml"
                path.write_text('[package]\nversion="1.2.3"')
            for ref in ("refs/tags/v1.2.3", "refs/pull/7/merge", "refs/heads/main"):
                self.assertEqual(version(root, ref), ("1.2.3", "42"))
            for tag in ("v1.2.4", "v1.2.3-extra", "v"):
                with self.assertRaises(ValueError):
                    version(root, "refs/tags/" + tag)
            path.write_text('[package]\nversion="1.2.2"')
            with self.assertRaises(ValueError):
                version(root, "refs/heads/main")

    def test_mobile_identity_and_build(self):
        fields = dict(CFBundleIdentifier="com.example.amtManager",
                      CFBundleShortVersionString="1.0.0", CFBundleVersion="4")
        expected = ("1.0.0", "4")
        ios(fields, expected)
        with self.assertRaises(ValueError):
            ios(dict(fields, CFBundleVersion="3"), expected)
        text = "package: name='com.example.amt_manager' versionCode='4' versionName='1.0.0'"
        android(text, expected)
        with self.assertRaises(ValueError):
            android(text.replace("amt_manager", "other"), expected)

    @patch("release_identity.subprocess.check_output",
           return_value="package: name='com.example.amt_manager' versionCode='4' versionName='1.0.0'")
    @patch("release_identity.subprocess.run")
    def test_signed_package_or_tool_failure_stops_rehearsal(self, run, _):
        with TemporaryDirectory() as directory:
            root = Path(directory)
            for ext in ("apk", "aab"):
                with ZipFile(root / ("app-release." + ext), "w") as archive:
                    archive.writestr("marker", "data")
            for code, message in [(0, ""), (1, "Invalid archive"), (2, "unknown option")]:
                run.return_value = SimpleNamespace(returncode=code, stdout="", stderr=message)
                with self.assertRaises(ValueError):
                    check_android(root, root, ("1.0.0", "4"))
            run.return_value = SimpleNamespace(returncode=1, stdout="", stderr="Missing META-INF/MANIFEST.MF")
            check_android(root, root, ("1.0.0", "4"))
            with ZipFile(root / "app-release.aab", "a") as archive:
                archive.writestr("META-INF/DEMO.RSA", "synthetic")
            with self.assertRaises(ValueError):
                check_android(root, root, ("1.0.0", "4"))


if __name__ == "__main__":
    unittest.main()
