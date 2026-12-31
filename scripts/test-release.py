"""Synthetic archive checks. No signing credentials or publication calls."""
from contextlib import redirect_stdout
from hashlib import sha256
from io import BytesIO, StringIO
import json
from pathlib import Path
import runpy
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import release_sbom

verify = runpy.run_path(str(Path(__file__).with_name("verify-release.py")))
prepare = verify["prepare"]


class CandidateTests(unittest.TestCase):
    def setUp(self):
        base = tempfile.TemporaryDirectory()
        self.addCleanup(base.cleanup)
        self.root = Path(base.name)
        self.out = self.root / "out"
        for kind, filename in (verify["PUBLIC"] | verify["PRIVATE"]).items():
            group = "android" if kind == "android-bundle" else kind
            path = self.root / ("amt_manager-" + group) / filename
            path.parent.mkdir(exist_ok=True)
            if kind == "relay-linux":
                path.write_bytes(b"\x7fELF\x02example")
            elif kind == "linux":
                self.linux = path
                self.write_linux(0o755)
            else:
                with zipfile.ZipFile(path, "w") as z:
                    for name in verify["REQUIRED"][kind]:
                        z.writestr(name, "example")

    def write_linux(self, mode):
        with tarfile.open(self.linux, "w:xz") as t:
            for name in verify["REQUIRED"]["linux"]:
                info = tarfile.TarInfo("./" + name)
                info.mode = mode
                info.size = 1
                t.addfile(info, BytesIO(b"x"))

    def test_public_allowlist(self):
        (self.linux.parent / "extra.txt").write_text("private")
        prepare(self.root, self.out)
        self.assertEqual({p.name for p in self.out.iterdir()},
                         {"amt_manager-windows.zip", "amt_manager-linux.tar.xz",
                          "amt_manager-relay", "SHA256SUMS"})
        with self.assertRaises(FileExistsError):
            prepare(self.root, self.out)

    def test_sbom_is_checked_and_covered_by_the_manifest(self):
        prepare(self.root, self.out)
        bom = {"bomFormat": "CycloneDX", "metadata": {"component": {
            "name": "amt_manager", "version": "abc"}}, "components": [
                {"properties": [{"name": "syft:location:0:path", "value": "/" + name}]}
                for name in release_sbom.LOCKS]}
        data = json.dumps(bom).encode()
        with self.assertRaises(ValueError):
            release_sbom.check(data, "other")
        with patch.object(release_sbom.subprocess, "check_output", return_value=data):
            release_sbom.stage(self.out, "abc")
            with self.assertRaises(FileExistsError):
                release_sbom.stage(self.out, "abc")
        self.assertEqual((self.out / release_sbom.NAME).read_bytes(), data)
        self.assertIn(f"{sha256(data).hexdigest()}  {release_sbom.NAME}",
                      (self.out / "SHA256SUMS").read_text().splitlines())
        bom["components"].pop()
        with self.assertRaises(ValueError):
            release_sbom.check(json.dumps(bom), "abc")

    def downloads(self):
        prepare(self.root, self.out)
        inventory = self.out / release_sbom.NAME
        inventory.write_bytes(b"synthetic inventory")
        manifest = self.out / "SHA256SUMS"
        with manifest.open("a") as stream:
            stream.write(f"{sha256(inventory.read_bytes()).hexdigest()}  {inventory.name}\n")
        return manifest

    def test_downloads_must_match_the_entire_manifest(self):
        manifest = self.downloads()
        check = verify["check_downloads"]
        check(self.out)
        original = manifest.read_text()
        for invalid in (original + original, original.splitlines()[0],
                        original.replace("amt_manager-relay", "../outside"), "malformed"):
            manifest.write_text(invalid)
            with self.assertRaises(ValueError):
                check(self.out)
        manifest.write_text(original)
        extra = self.out / "unlisted"
        extra.write_text("extra")
        with self.assertRaises(ValueError):
            check(self.out)
        extra.unlink()
        for name in [*verify["PUBLIC"].values(), release_sbom.NAME]:
            path = self.out / name
            data = path.read_bytes()
            path.write_bytes(b"corrupted")
            with self.assertRaisesRegex(ValueError, "Checksum mismatch"):
                check(self.out)
            path.unlink()
            with self.assertRaises(ValueError):
                check(self.out)
            path.write_bytes(data)

    def test_download_rejects_damaged_zip_even_when_checksum_matches(self):
        manifest = self.downloads()
        path = self.out / verify["PUBLIC"]["windows"]
        old = sha256(path.read_bytes()).hexdigest()
        path.write_bytes(b"damaged")
        manifest.write_text(manifest.read_text().replace(old, sha256(path.read_bytes()).hexdigest()))
        with self.assertRaises(zipfile.BadZipFile):
            verify["check_downloads"](self.out)

    def test_missing_android_runtime(self):
        for kind in ("android", "android-bundle"):
            path = self.root / "amt_manager-android" / verify["PRIVATE"][kind]
            original = path.read_bytes()
            with self.subTest(kind=kind):
                with zipfile.ZipFile(path, "w") as z:
                    for name in verify["REQUIRED"][kind]:
                        if not name.endswith("arm64-v8a/libc++_shared.so"):
                            z.writestr(name, "example")
                with self.assertRaisesRegex(ValueError, r"libc\+\+_shared"):
                    prepare(self.root, self.out)
                self.assertFalse(self.out.exists())
            path.write_bytes(original)

    def test_missing_artifact(self):
        for kind, filename in (verify["PUBLIC"] | verify["PRIVATE"]).items():
            group = "android" if kind == "android-bundle" else kind
            path = self.root / ("amt_manager-" + group) / filename
            original = path.read_bytes()
            with self.subTest(kind=kind):
                path.unlink()
                with self.assertRaises(ValueError) as error:
                    prepare(self.root, self.out)
                self.assertIn(filename, str(error.exception))
                self.assertFalse(self.out.exists())
            path.write_bytes(original)

    def test_incomplete_windows(self):
        with zipfile.ZipFile(self.root / "amt_manager-windows/amt_manager-windows.zip", "w") as z:
            z.writestr("amt_manager.exe", "runner only")
        with self.assertRaisesRegex(ValueError, "amt_manager_core.dll"):
            prepare(self.root, self.out)
        self.assertFalse(self.out.exists())

    def test_permissions(self):
        self.write_linux(0o644)
        with self.assertRaisesRegex(ValueError, "executable"):
            prepare(self.root, self.out)


if __name__ == "__main__":
    with redirect_stdout(StringIO()):
        unittest.main()
