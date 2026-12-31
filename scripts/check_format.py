"""Fail for formatter differences on new or edited lines of a PR merge."""
import difflib
import os
from pathlib import Path
import re
import subprocess
import sys


def git(*args):
    return subprocess.check_output(["git", "--literal-pathspecs", *args])


def sources(base):
    names = git("diff", "--name-only", "-z", "--diff-filter=ACMR", base, "HEAD")
    for name in names.split(b"\0"):
        path = Path(os.fsdecode(name))
        if path.suffix not in {".rs", ".dart"} or path.is_symlink():
            continue
        if path.is_relative_to("lib/bridge") or path == Path("rust-core/src/frb_generated.rs"):
            continue  # The binding job compares these with generated output.
        yield path


def changed_ranges(diff):
    for match in re.finditer(rb"^@@ -[0-9,]+ \+(\d+)(?:,(\d+))? @@", diff, re.M):
        start = int(match[1]) - 1
        count = int(match[2] or 1)
        if count:
            yield range(start, start + count)


def unformatted(original, formatted, changed):
    matcher = difflib.SequenceMatcher(None, original.splitlines(keepends=True),
                                      formatted.splitlines(keepends=True), autojunk=False)
    for operation, start, end, _, _ in matcher.get_opcodes():
        if operation == "equal":
            continue
        # For an insertion between lines, consider either adjacent changed line.
        if start == end:
            start, end = start - 1, end + 1
        for lines in changed:
            if start < lines.stop and end > lines.start:
                yield max(start, lines.start) + 1
                break


def main(base):
    failed = False
    for path in sources(base):
        diff = git("diff", "--no-color", "--unified=0", base, "HEAD", "--", str(path))
        changed = list(changed_ranges(diff))
        if not changed:
            continue
        source = path.read_bytes()
        if path.suffix == ".dart":
            formatted = subprocess.check_output([
                "dart", "format", "--output=show", "--summary=none", "--", str(path)])
        else:
            formatted = subprocess.check_output([
                "rustfmt", "--edition", "2021", "--config", "skip_children=true",
                "--emit", "stdout"], input=source)
        for line in unformatted(source, formatted, changed):
            print(f"Format {str(path)!r} near line {line}")
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
