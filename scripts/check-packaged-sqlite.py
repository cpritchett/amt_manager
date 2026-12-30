"""Smoke-test only a trusted desktop package built on this runner."""
import ctypes
from pathlib import Path
import sys
import tarfile
import tempfile
import zipfile


def read_library(archive):
    if archive.suffix == ".zip":
        with zipfile.ZipFile(archive) as bundle:
            return "sqlite3.dll", bundle.read("sqlite3.dll")
    with tarfile.open(archive, "r:xz") as bundle:
        member = next((m for m in bundle if m.name.removeprefix("./") == "lib/libsqlite3.so"), None)
        if member is None or not member.isfile():
            raise ValueError("Missing lib/libsqlite3.so")
        return "libsqlite3.so", bundle.extractfile(member).read()


def exercise(library):
    # Load the archive's exact file, even if system SQLite is available.
    sql = ctypes.CDLL(str(library.resolve()))
    db = ctypes.c_void_p()
    sql.sqlite3_open_v2.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p),
                                    ctypes.c_int, ctypes.c_char_p]
    sql.sqlite3_close_v2.argtypes = [ctypes.c_void_p]
    sql.sqlite3_changes.argtypes = [ctypes.c_void_p]
    sql.sqlite3_exec.argtypes = [ctypes.c_void_p, ctypes.c_char_p,
                                 ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
    open_readwrite_create = 0x02 | 0x04
    if sql.sqlite3_open_v2(b":memory:", ctypes.byref(db), open_readwrite_create, None):
        raise RuntimeError("Packaged SQLite failed to open a database")
    try:
        statement = b"CREATE TABLE probe (n INTEGER); INSERT INTO probe VALUES (42);"
        if sql.sqlite3_exec(db, statement, None, None, None) or sql.sqlite3_changes(db) != 1:
            raise RuntimeError("Packaged SQLite write failed")
    finally:
        if sql.sqlite3_close_v2(db):
            raise RuntimeError("Packaged SQLite failed to close")
    print(f"Verified {library.name} from the packaged archive")


if __name__ == "__main__":
    import subprocess

    if sys.argv[1] == "--load":
        exercise(Path(sys.argv[2]))
    else:
        name, data = read_library(Path(sys.argv[1]))
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / name
            path.write_bytes(data)
            # Windows holds the loaded DLL open until the child exits.
            subprocess.run([sys.executable, __file__, "--load", str(path)], check=True)
