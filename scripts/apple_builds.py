"""Decide which hosted Mac jobs to run. Unrecognized inputs request both."""
import os
import re
import subprocess

BOTH = frozenset({"macos", "ios"})

# These paths cannot change an Apple application bundle. Keep this list narrow.
NON_APPLE = (
    "android/", "linux/", "windows/", "web/", "relay-server/", "test/",
    "docs/", "theme/", "rust-core/tests/", "tool/visual/", ".github/ISSUE_TEMPLATE/",
)
SUPPORT_FILES = {
    ".gitignore", ".github/pull_request_template.md", ".github/workflows/README.md",
    ".github/workflows/handbook.yml", "book.toml", "scripts/check-handbook.py",
    ".github/workflows/quality.yml", ".github/workflows/labeler.yml",
    ".github/workflows/scorecard.yml", ".github/labeler.yml", ".github/release.yml",
    "scripts/check-loopback.sh", "scripts/flutter_coverage.py", "scripts/test-flutter-coverage.py",
    "scripts/check-inputs.sh", "scripts/check-advisories.py",
    "scripts/build-android-packages.sh", "scripts/test-android-packages.sh",
    "scripts/build-android-rust.sh", "analysis_options.yaml", "LICENSE",
    "README.md", "ROADMAP.md", "CONTRIBUTING.md", "SECURITY.md", "scripts/README.md",
}


def select(paths, *, pr):
    wanted = set()
    for path in paths:
        if path.startswith(NON_APPLE) or path in SUPPORT_FILES:
            continue
        if path.startswith("ios/") or path == "scripts/build-ios-rust.sh":
            wanted.add("ios")
        elif path.startswith("macos/") or path == "scripts/build-desktop-rust.sh":
            wanted.add("macos")
        elif pr and path == "lib/demo.dart":
            continue
        elif (pr and path.startswith(("lib/demo/", "lib/screens/", "lib/widgets/", "lib/models/",
                                      "lib/providers/", "lib/services/", "lib/utils/"))
              and path.endswith(".dart")):
            # Flutter tests and three non-Apple builds still run on this PR.
            # Branch pushes exercise these changes on both Apple platforms.
            continue
        else:
            return BOTH
    return wanted


def plan(event, ref, base, force=False):
    pr = event == "pull_request"
    if force or not (pr or (event == "push" and ref.startswith("refs/heads/"))):
        return BOTH
    if not re.fullmatch("[0-9a-f]{40}", base) or base == "0" * 40:
        return BOTH
    try:
        # The checked-out PR merge includes the base as its first parent.
        # For a multi-commit push the old tip may be outside our shallow clone.
        raw = subprocess.check_output(
            ["git", "diff", "--no-renames", "--no-ext-diff", "--name-only",
             "-z", base, "HEAD", "--"], stderr=subprocess.PIPE
        )
    except (OSError, subprocess.CalledProcessError):
        print("::warning::Could not compare revisions. Requesting both Apple builds.")
        return BOTH
    return select((os.fsdecode(p) for p in raw.split(b"\0") if p), pr=pr)


if __name__ == "__main__":
    jobs = plan(os.environ["GITHUB_EVENT_NAME"], os.environ["GITHUB_REF"],
                os.environ.get("BASE_SHA", ""), os.environ.get("FULL_APPLE") == "true")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as outputs:
        for name in sorted(BOTH):
            print(f"{name}={'true' if name in jobs else 'false'}", file=outputs)
            print(f"{name} — {'build' if name in jobs else 'skip'}")
