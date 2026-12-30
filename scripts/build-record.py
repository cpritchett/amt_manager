"""Emit only public build metadata. Never dump a runner's environment."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess


def run(program, *args):
    return subprocess.check_output(
        [shutil.which(program) or program, *args], text=True, stderr=subprocess.STDOUT
    ).strip()


job = os.environ["GITHUB_JOB"]
record = {
    "commit": run("git", "rev-parse", "HEAD"),
    "job": job,
    "runner": {k: os.environ.get(k) for k in
               ("RUNNER_OS", "RUNNER_ARCH", "ImageOS", "ImageVersion")},
    "rust": run("rustc", "-Vv"),
    "cargo": run("cargo", "-V"),
}
if run("rustc", "-V").split()[1] != os.environ["RUST_VERSION"]:
    raise SystemExit("Wrong Rust toolchain")
locks = ["rust-core/Cargo.lock", "relay-server/Cargo.lock", "pubspec.lock"]
if job != "build-relay-server":
    sdk = json.loads(run("flutter", "--version", "--machine"))
    record["flutter"] = {k: sdk[k] for k in
                         ("frameworkVersion", "frameworkRevision", "engineRevision", "dartSdkVersion")}
    if sdk["frameworkRevision"] != os.environ["FLUTTER_REVISION"]:
        raise SystemExit("Wrong Flutter revision")
if job == "build-android":
    record["java"] = run("java", "-version")
    record["cargo-ndk"] = run("cargo", "ndk", "--version")
    record["ndk"] = (Path(os.environ["ANDROID_NDK_HOME"]) / "source.properties").read_text()
    locks.append("android/gradle/wrapper/gradle-wrapper.properties")
if os.environ.get("RUNNER_OS") == "macOS":
    record["xcode"] = run("xcodebuild", "-version")
subprocess.run(["git", "diff", "--exit-code", "HEAD", "--", *locks], check=True)
record["sha256"] = {file: hashlib.sha256(Path(file).read_bytes()).hexdigest() for file in locks}
print(json.dumps(record, indent=2))
