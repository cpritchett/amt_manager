"""Decide which platform build jobs to run. Unrecognized inputs request all.

Path gating is a pull-request optimization only. Pushes, tags, scheduled runs
and manual dispatches always return the complete matrix.
"""
import os
import re
import subprocess

ALL = frozenset({
    "bindings", "linux", "windows", "android", "macos", "ios", "relay",
})
DESKTOP = frozenset({"linux", "windows", "macos"})
UI_APP_JOBS = frozenset({"linux", "windows", "android"})

# These paths cannot change a packaged application or its release rehearsal.
# Keep this allowlist narrow: anything not named here requests every build.
NO_BUILD_PREFIXES = (
    "docs/", "test/", "tool/visual/", "theme/", "web/", "rust-core/tests/",
    ".github/ISSUE_TEMPLATE/",
)
NO_BUILD_FILES = frozenset({
    ".gitignore", ".github/pull_request_template.md", ".github/workflows/README.md",
    ".github/workflows/handbook.yml", ".github/workflows/quality.yml",
    ".github/workflows/labeler.yml", ".github/workflows/scorecard.yml",
    ".github/workflows/codeql.yml", ".github/workflows/pullfrog.yml",
    ".github/labeler.yml", ".github/dependabot.yml", ".github/release.yml",
    "book.toml", "analysis_options.yaml", "LICENSE", "README.md", "ROADMAP.md",
    "CONTRIBUTING.md", "SECURITY.md", "scripts/README.md",
    "scripts/check-advisories.py", "scripts/check-handbook.py",
    "scripts/check-inputs.sh", "scripts/check-loopback.sh",
    "scripts/flutter_coverage.py", "scripts/test-android-packages.sh",
    "scripts/test-flutter-coverage.py", "scripts/test-release-identity.py",
})

# Exact paths that only feed one platform or a narrow set of build jobs.
FILE_JOBS = {
    "packaging/windows.iss": frozenset({"windows"}),
    "scripts/build-android-packages.sh": frozenset({"android"}),
    "scripts/build-android-rust.sh": frozenset({"android"}),
    "scripts/build-desktop-rust.sh": DESKTOP,
    "scripts/build-ios-rust.sh": frozenset({"ios"}),
    "scripts/check-packaged-sqlite.py": frozenset({"linux", "windows"}),
    "scripts/preview-deb.sh": frozenset({"linux"}),
    "scripts/preview-dmg.sh": frozenset({"macos"}),
    "scripts/test-installer.ps1": frozenset({"windows"}),
    "scripts/test-portable.sh": frozenset({"linux"}),
}

PLATFORM_PREFIXES = (
    ("android/", frozenset({"android"})),
    ("ios/", frozenset({"ios"})),
    ("linux/", frozenset({"linux"})),
    ("macos/", frozenset({"macos"})),
    ("relay-server/", frozenset({"relay"})),
    ("windows/", frozenset({"windows"})),
)

UI_DART_PREFIXES = (
    "lib/screens/", "lib/widgets/", "lib/models/", "lib/providers/",
    "lib/services/", "lib/utils/",
)


def jobs_for(path):
    if path in NO_BUILD_FILES or path.startswith(NO_BUILD_PREFIXES):
        return frozenset()
    if path in FILE_JOBS:
        return FILE_JOBS[path]
    for prefix, jobs in PLATFORM_PREFIXES:
        if path.startswith(prefix):
            return jobs
    if path == "lib/demo.dart" or (
            path.startswith("lib/demo/") and path.endswith(".dart")):
        return frozenset()
    if path.startswith(UI_DART_PREFIXES) and path.endswith(".dart"):
        # Flutter analysis/tests and the three non-Apple builds still check
        # platform-independent UI Dart on PRs. Branch pushes run the matrix.
        return UI_APP_JOBS
    return ALL


def select(paths):
    wanted = set()
    for path in paths:
        jobs = jobs_for(path)
        if jobs == ALL:
            return ALL
        wanted.update(jobs)
    return frozenset(wanted)


def plan(event, ref, base, force=False):
    if force or event != "pull_request":
        return ALL
    if not re.fullmatch("[0-9a-f]{40}", base) or base == "0" * 40:
        return ALL
    try:
        # The checked-out PR merge includes the base as its first parent.
        raw = subprocess.check_output(
            ["git", "diff", "--no-renames", "--no-ext-diff", "--name-only",
             "-z", base, "HEAD", "--"], stderr=subprocess.PIPE
        )
    except (OSError, subprocess.CalledProcessError):
        print("::warning::Could not compare revisions. Requesting all builds.")
        return ALL
    return select(os.fsdecode(p) for p in raw.split(b"\0") if p)


if __name__ == "__main__":
    jobs = plan(os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"],
                os.environ.get("BASE_SHA", ""),
                os.environ.get("FULL_BUILD") == "true")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as outputs:
        for name in sorted(ALL):
            print(f"{name}={'true' if name in jobs else 'false'}", file=outputs)
            print(f"{name} — {'build' if name in jobs else 'skip'}")
