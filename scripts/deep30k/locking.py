"""Hold the same inode across restarts. The kernel drops locks on exit."""
import os
from pathlib import Path


def lock_descriptor(fd: int) -> None:
    if os.name == "nt":
        import msvcrt
        msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
    else:
        import fcntl
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)


def acquire(path: Path) -> int:
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        lock_descriptor(fd)
        return fd
    except OSError as exc:
        os.close(fd)
        raise RuntimeError(f"locked: {path}") from exc
