"""Stage a CycloneDX inventory of the locked sources beside verified binaries."""
from hashlib import sha256
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

LOCKS = ("pubspec.lock", "rust-core/Cargo.lock", "relay-server/Cargo.lock")
NAME = "amt_manager.cdx.json"


def check(data, revision):
    bom = json.loads(data)
    root = bom["metadata"]["component"]
    if (bom.get("bomFormat") != "CycloneDX" or root.get("name") != "amt_manager"
            or root.get("version") != revision):
        raise ValueError("Unexpected SBOM format, project or source revision")
    locations = set()
    for component in bom["components"]:
        for prop in component.get("properties", []):
            if prop["name"].startswith("syft:location:") and prop["name"].endswith(":path"):
                locations.add(prop["value"].lstrip("/"))
    if locations != set(LOCKS):
        raise ValueError("Expected dependency records from all three lockfiles only")


def stage(candidate, revision):
    manifest = candidate / "SHA256SUMS"
    if not manifest.is_file():
        raise ValueError("Run verify-release.py before staging an SBOM")
    with TemporaryDirectory() as tmp:
        for name in LOCKS:
            destination = Path(tmp) / name
            destination.parent.mkdir(exist_ok=True)
            if Path(name).is_symlink():
                raise ValueError("Expected regular lockfiles")
            shutil.copyfile(name, destination)
        data = subprocess.check_output([
            "syft", "dir:.", "--source-name", "amt_manager", "--source-version",
            revision, "-o", "cyclonedx-json", "-q",
        ], cwd=tmp)
    check(data, revision)
    with (candidate / NAME).open("xb") as output:
        output.write(data)
    with manifest.open("a", encoding="ascii") as output:
        output.write(f"{sha256(data).hexdigest()}  {NAME}\n")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: release_sbom.py VERIFIED_CANDIDATE_DIRECTORY")
    subprocess.run(["git", "diff", "--quiet", "HEAD", "--", *LOCKS], check=True)
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    stage(Path(sys.argv[1]), revision)
