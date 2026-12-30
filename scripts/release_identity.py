"""Check source, tag and unsigned verification builds. No key material is read."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tomllib
import zipfile


def version(root, ref):
    line = re.search(r"^version: (\d+\.\d+\.\d+)\+([1-9]\d*)$", (root / "pubspec.yaml").read_text(), re.M)
    if not line:
        raise ValueError("Expected a Flutter version and positive build number")
    name, build = line.groups()
    for crate in ("rust-core", "relay-server"):
        package = tomllib.loads((root / crate / "Cargo.toml").read_text())["package"]
        if package["version"] != name:
            raise ValueError(f"{crate} version differs from pubspec")
    if ref.startswith("refs/tags/") and ref != f"refs/tags/v{name}":
        raise ValueError(f"Expected release tag v{name}")
    return name, build


def ios(info, expected):
    identity = (info["CFBundleIdentifier"], info["CFBundleShortVersionString"], info["CFBundleVersion"])
    if identity != ("com.example.amtManager", *expected):
        raise ValueError("Unexpected iOS identifier or version")


def android(badging, expected):
    fields = dict(re.findall(r"(\w+)='([^']*)'", badging.splitlines()[0]))
    if (fields["name"], fields["versionName"], fields["versionCode"]) != ("com.example.amt_manager", *expected):
        raise ValueError("Unexpected Android identifier or version")


def check_android(folder, tools, expected):
    apk = folder / "app-release.apk"
    android(subprocess.check_output([tools / "aapt", "dump", "badging", apk], text=True), expected)
    # Reject a signed APK, including v2/v3 signatures without META-INF entries.
    result = subprocess.run([tools / "apksigner", "verify", apk], capture_output=True, text=True)
    if result.returncode != 1 or "Missing META-INF/MANIFEST.MF" not in result.stdout + result.stderr:
        raise ValueError("Expected the unsigned Android verification APK")
    for path in (apk, folder / "app-release.aab"):
        with zipfile.ZipFile(path) as archive:
            if any(re.fullmatch(r"META-INF/[^/]+\.(SF|RSA|DSA|EC)", member, re.I)
                   for member in archive.namelist()):
                raise ValueError("Unexpected Android signing material")


if __name__ == "__main__":
    expected = version(Path.cwd(), os.environ.get("GITHUB_REF", ""))
    if sys.argv[1:] == ["android"]:
        tools = Path(os.environ["ANDROID_HOME"]) / "build-tools" / "36.1.0"
        check_android(Path("build/verification"), tools, expected)
    elif sys.argv[1:] == ["ios"]:
        ios(plistlib.loads(Path("build/ios/iphoneos/Runner.app/Info.plist").read_bytes()), expected)
    elif len(sys.argv) != 1:
        raise SystemExit("usage: release_identity.py [android|ios]")
    print("+".join(expected))
