"""Inspect downloaded build artifacts without extracting or executing their contents."""
from hashlib import file_digest
from pathlib import Path
import shutil
import sys
import tarfile
import zipfile

PUBLIC = {
    "linux": "amt_manager-linux.tar.xz",
    "windows": "amt_manager-windows.zip",
    "relay-linux": "amt_manager-relay",
}
PRIVATE = {
    "macos": "amt_manager-macos.zip",
    "ios": "amt_manager-ios-unsigned.zip",
    "android": "app-release.apk",
    "android-bundle": "app-release.aab",
}
FRAMES = "AMT Manager.app/Contents/Frameworks/"
DESKTOP = {"data/icudtl.dat", "data/flutter_assets/AssetManifest.bin", "data/flutter_assets/NOTICES.Z"}
REQUIRED = {
    "linux": DESKTOP | {"amt_manager", "lib/libapp.so", "lib/libflutter_linux_gtk.so",
                        "lib/libamt_manager_core.so"},
    "windows": DESKTOP | {"amt_manager.exe", "amt_manager_core.dll", "flutter_windows.dll",
                          "data/app.so", "flutter_secure_storage_windows_plugin.dll"},
    "ios": {"Runner.app/Runner", "Runner.app/Frameworks/Flutter.framework/Flutter",
            "Runner.app/Frameworks/amt_manager_core.framework/amt_manager_core"},
    "macos": {"AMT Manager.app/Contents/MacOS/AMT Manager",
              FRAMES + "FlutterMacOS.framework/Versions/A/FlutterMacOS",
              FRAMES + "amt_manager_core.framework/Versions/A/amt_manager_core"},
}
for kind, prefix in (("android", ""), ("android-bundle", "base/")):
    REQUIRED[kind] = {f"{prefix}lib/{abi}/{lib}.so"
                      for abi in ("arm64-v8a", "armeabi-v7a", "x86_64")
                      for lib in ("libapp", "libflutter", "libamt_manager_core", "libc++_shared")}


def check(kind, path):
    if not path.is_file() or path.is_symlink() or path.stat().st_size == 0:
        raise ValueError(f"Missing or invalid {path.name}")
    if kind == "relay-linux":
        with path.open("rb") as stream:
            if stream.read(5) != b"\x7fELF\x02":
                raise ValueError("Expected a 64-bit Linux relay")
        return
    if kind == "linux":
        with tarfile.open(path, "r:xz") as archive:
            files = {m.name.removeprefix("./"): m for m in archive if m.isfile() and m.size}
            if "amt_manager" not in files or not files["amt_manager"].mode & 0o111:
                raise ValueError("Linux runner is missing or not executable")
    else:
        with zipfile.ZipFile(path) as archive:
            files = {m.filename.replace(chr(92), "/"): m for m in archive.infolist()
                     if not m.is_dir() and m.file_size}
            if archive.testzip() is not None:
                raise ValueError(f"Damaged archive {path.name}")
    missing = REQUIRED[kind].difference(files)
    if missing:
        raise ValueError(f"{kind} missing {sorted(missing)}")


def prepare(root, out):
    paths = {}
    for kind, name in (PUBLIC | PRIVATE).items():
        group = "android" if kind == "android-bundle" else kind
        path = root / ("amt_manager-" + group) / name
        check(kind, path)
        print("Checked", name)
        paths[kind] = path

    # Never expand a wildcard from the build jobs into a public release.
    out.mkdir()
    checksums = []
    for kind, name in sorted(PUBLIC.items()):
        destination = out / name
        shutil.copyfile(paths[kind], destination)
        with destination.open("rb") as stream:
            checksums.append(f"{file_digest(stream, 'sha256').hexdigest()}  {name}\n")
    (out / "SHA256SUMS").write_text("".join(checksums), encoding="ascii")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: verify-release.py DOWNLOAD_DIRECTORY NEW_OUTPUT_DIRECTORY")
    prepare(Path(sys.argv[1]), Path(sys.argv[2]))
