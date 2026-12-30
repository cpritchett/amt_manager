"""Check local Git revisions for overlapping changes, without checking them out."""
import argparse
from itertools import combinations
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def git(*args, env=None):
    return subprocess.check_output(["git", *args], env=env, text=True).strip()


def merge(left, right, env):
    result = subprocess.run(
        ["git", "merge-tree", "--write-tree", "--name-only", "--no-messages",
         "-z", left, right], stdout=subprocess.PIPE, env=env, check=False)
    if result.returncode not in (0, 1):
        raise RuntimeError("git merge-tree failed")
    tree, *paths = result.stdout.rstrip(b"\0").split(b"\0")
    if not tree or (result.returncode and not paths):
        raise RuntimeError("Missing merge result")
    return tree.decode("ascii"), [os.fsdecode(path) for path in paths]


def project(base, heads, env):
    current = base
    tree = None
    for name, oid in heads:
        tree, conflicts = merge(current, oid, env)
        if conflicts:
            print(f"Combined tree conflicts at {name}", *map(repr, conflicts))
            return None
        # Preserve ancestry for the next three-way merge. No ref is updated.
        current = git("commit-tree", tree, "-p", current, "-p", oid,
                      "-m", "Temporary integration check", env=env)
    return tree


def check(refs, env):
    commits = [(ref, git("rev-parse", "--verify", "--end-of-options",
                         ref + "^{commit}", env=env)) for ref in refs]
    if len({oid for _, oid in commits}) != len(commits):
        raise ValueError("Supply distinct commits")
    for name, oid in commits:
        print(name, oid)
    failed = False
    for (a, left), (b, right) in combinations(commits, 2):
        _, paths = merge(left, right, env)
        if paths:
            failed = True
            print(f"Conflict {a} + {b}", *map(repr, paths))
    if failed:
        return 1
    (_, base), *heads = commits
    forward = project(base, heads, env)
    reverse = project(base, reversed(heads), env)
    if not forward or not reverse:
        return 1
    if forward != reverse:
        print("Different trees in forward and reverse order", forward, reverse)
        return 1
    print("Same tree in forward and reverse order", forward)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base")
    parser.add_argument("heads", nargs="+")
    args = parser.parse_args()
    objects = Path(git("rev-parse", "--git-path", "objects")).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        env = os.environ.copy()
        alternates = env.get("GIT_ALTERNATE_OBJECT_DIRECTORIES")
        env["GIT_OBJECT_DIRECTORY"] = tmp
        env["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = os.pathsep.join(
            item for item in (str(objects), alternates) if item)
        for role in ("AUTHOR", "COMMITTER"):
            env[f"GIT_{role}_NAME"] = "Integration check"
            env[f"GIT_{role}_EMAIL"] = "fixture@example.invalid"
        return check([args.base, *args.heads], env)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.CalledProcessError, RuntimeError, ValueError) as error:
        print(error, file=sys.stderr)
        sys.exit(2)
