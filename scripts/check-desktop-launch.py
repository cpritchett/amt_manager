"""Cold-launch a trusted extracted package in a disposable profile."""
from contextlib import closing
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time

WINDOWS = sys.platform == "win32"
DATABASE = "amt_credentials.db"


def profile(root):
    env = os.environ.copy()
    if WINDOWS:
        # Windows resolves Documents through Known Folders, ignoring HOME.
        # Never run this probe against a contributor's account.
        if env.get("RUNNER_ENVIRONMENT") != "github-hosted" or env.get("GITHUB_ACTIONS") != "true":
            raise RuntimeError("Requires a disposable GitHub-hosted Windows runner")
        docs = subprocess.check_output(
            ["pwsh", "-NoProfile", "-Command", "[Environment]::GetFolderPath('MyDocuments')"],
            text=True).strip()
        home = Path(docs)
        if not home.is_absolute() or not home.is_dir():
            raise RuntimeError("No Windows Documents folder")
    else:
        home = root / "home"
        home.mkdir()
        env.update(HOME=str(home), XDG_CONFIG_HOME=str(home / "config"),
                   XDG_DATA_HOME=str(home / "data"), XDG_CACHE_HOME=str(home / "cache"))
        env.pop("DBUS_SESSION_BUS_ADDRESS", None)
    if list(home.rglob(DATABASE)):
        raise RuntimeError("Expected a fresh profile")
    return home, env


def loaded(pid, core):
    if WINDOWS:
        result = subprocess.run(
            ["pwsh", "-NoProfile", "-Command",
             f"(Get-Process -Id {pid} -ErrorAction Stop).Modules.FileName"],
            capture_output=True, text=True, timeout=10, check=True)
        return core in map(Path, result.stdout.splitlines())
    return any(line.endswith(" " + str(core))
               for line in Path(f"/proc/{pid}/maps").read_text().splitlines())


def inspect_database(path, first):
    # A read-only connection cannot manufacture a missing schema.
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
        if db.execute("PRAGMA quick_check").fetchone() != ("ok",):
            raise RuntimeError("Database failed its integrity check")
        db.execute("SELECT device_id FROM credentials LIMIT 0")
        value = db.execute("SELECT value FROM app_config WHERE key = 'launch_test'").fetchone()
        if value != (None if first else ("retained",)):
            raise RuntimeError("Profile did not survive the cold launch")


def launch(bundle, home, env, *, first=False, fallback=False):
    exe = bundle / ("amt_manager.exe" if WINDOWS else "amt_manager")
    core = bundle / ("amt_manager_core.dll" if WINDOWS else "lib/libamt_manager_core.so")
    with tempfile.TemporaryFile() as output, subprocess.Popen(
        [exe], cwd=bundle, env=env, stdout=output, stderr=subprocess.STDOUT
    ) as app:
        try:
            deadline = time.monotonic() + 60
            while time.monotonic() < deadline:
                time.sleep(0.5)
                if app.poll() is not None:
                    raise RuntimeError("Client exited during startup")
                databases = list(home.rglob(DATABASE))
                if len(databases) > 1:
                    raise RuntimeError("Unexpected second database")
                if not databases:
                    continue
                path = databases[0]
                try:
                    inspect_database(path, first)
                except sqlite3.OperationalError:
                    continue  # Initial schema transaction may still be open.
                if fallback:
                    # Linux release builds log this fixed, redacted startup message.
                    if b"Native core unavailable" not in os.pread(output.fileno(), 65536, 0):
                        continue
                if loaded(app.pid, core) == fallback:
                    continue
                time.sleep(1)
                if app.poll() is None:
                    return path
            raise RuntimeError("Timed out waiting for desktop startup")
        finally:
            if app.poll() is None:
                app.terminate()
                try:
                    app.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    app.kill()


def run(source, candidate):
    if not WINDOWS and not sys.platform.startswith("linux"):
        raise RuntimeError("Use Linux or a disposable hosted Windows runner")
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        home, env = profile(root)
        first = shutil.copytree(source, root / "first install")
        path = launch(first, home, env, first=True)
        print("Clean launch opened the database and loaded the bundled core", flush=True)
        with closing(sqlite3.connect(path.as_uri() + "?mode=rw", uri=True)) as db, db:
            db.execute("INSERT INTO app_config VALUES ('launch_test', 'retained')")
        shutil.rmtree(first)
        second = shutil.copytree(candidate, root / "replacement")
        if not WINDOWS:
            # Only modify our disposable copy. The original package stays intact.
            core = second / "lib/libamt_manager_core.so"
            parked = root / "missing-core"
            core.rename(parked)
            if launch(second, home, env, fallback=True) != path:
                raise RuntimeError("Fallback opened a different profile")
            print("Missing core triggered relay fallback", flush=True)
            parked.rename(core)
        for step in ["Replacement", "Cold restart"]:
            if launch(second, home, env) != path:
                raise RuntimeError("Client changed database location")
            print(step + " preserved the profile and loaded the bundled core", flush=True)


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit("Usage: check-desktop-launch.py FIRST_BUNDLE [REPLACEMENT_BUNDLE]")
    run(Path(sys.argv[1]), Path(sys.argv[-1]))
