#!/usr/bin/env python3
"""Cross-platform build helper for the CueSmith native CLI executable."""

from __future__ import annotations

import argparse
import ctypes
import datetime
import hashlib
import json
import os
import platform
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
import time
import unittest.mock
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Iterator

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from legal_manifest import read_release_version  # noqa: E402


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def expected_binary_path(root: Path, mode: str) -> Path:
    exe = "cuesmith.exe" if os.name == "nt" else "cuesmith"
    return root / "_build" / "native" / mode / "build" / "cmd" / "cuesmith" / exe


def candidate_binary_paths(
    root: Path, mode: str, *, is_windows: bool | None = None
) -> tuple[Path, ...]:
    if is_windows is None:
        is_windows = os.name == "nt"
    build_dir = root / "_build" / "native" / mode / "build" / "cmd" / "cuesmith"
    if is_windows:
        return (build_dir / "cuesmith.exe",)
    return (build_dir / "cuesmith", build_dir / "cuesmith.exe")


def _is_junction(path: Path) -> bool:
    isjunction = getattr(os.path, "isjunction", None)
    return bool(isjunction(path)) if isjunction is not None else False


def validate_out_path(
    out_path: Path | str, *, is_windows: bool | None = None
) -> Path:
    if is_windows is None:
        is_windows = os.name == "nt"
    raw = str(out_path)
    seps: tuple[str, ...] = ("/", "\\") if is_windows else ("/",)
    if not raw or raw.endswith(seps):
        raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    if (
        is_windows
        and len(raw) >= 2
        and raw[0].isascii()
        and raw[0].isalpha()
        and raw[1] == ":"
    ):
        body = raw[2:]
        if not body:
            raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    else:
        body = raw
    normalized = body.replace("\\", "/") if is_windows else body
    last_segment = normalized.rsplit("/", 1)[-1]
    if last_segment in ("", ".", ".."):
        raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    p = Path(raw)
    if p.is_symlink() or _is_junction(p):
        raise SystemExit(f"refusing to overwrite symlink/junction destination: {raw!r}")
    if p.exists() and p.is_dir():
        raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    return p


def _validate_copy_target_stat(st: os.stat_result, dst: Path) -> None:
    if stat.S_ISLNK(st.st_mode):
        raise SystemExit(f"refusing to overwrite symlink destination: {dst}")
    if stat.S_ISDIR(st.st_mode):
        raise SystemExit(
            f"refusing to copy file into pre-existing directory: {dst}"
        )
    if not stat.S_ISREG(st.st_mode):
        raise SystemExit(f"destination path is not a regular file: {dst}")


def validate_copy_target(dst: Path) -> None:
    if dst.is_symlink() or _is_junction(dst):
        raise SystemExit(f"refusing to overwrite symlink/junction destination: {dst}")
    if dst.is_dir():
        raise SystemExit(
            f"refusing to copy file into pre-existing directory: {dst}"
        )
    if dst.exists() and not dst.is_file():
        raise SystemExit(f"destination path is not a regular file: {dst}")


def validate_copy_parent(parent: Path) -> None:
    probe = parent
    while not probe.exists() and not probe.is_symlink() and not _is_junction(probe):
        next_probe = probe.parent
        if next_probe == probe:
            break
        probe = next_probe
    if probe.is_symlink() or _is_junction(probe):
        raise SystemExit(
            f"refusing to use symlink/junction parent directory: {probe}"
        )
    if parent.is_symlink() or _is_junction(parent):
        raise SystemExit(
            f"refusing to use symlink/junction parent directory: {parent}"
        )
    if parent.exists() and not parent.is_dir():
        raise SystemExit(
            f"destination parent must be a directory, not a file: {parent}"
        )


@contextmanager
def _pin_win32_dir_handle(dir_path: Path) -> Iterator[int]:
    """Pin a Windows directory handle without FILE_SHARE_DELETE to forbid rename/delete."""
    from ctypes import wintypes

    FILE_LIST_DIRECTORY = 0x0001
    FILE_SHARE_READ = 0x0001
    FILE_SHARE_WRITE = 0x0002
    OPEN_EXISTING = 3
    FILE_FLAG_BACKUP_SEMANTICS = 0x02000000
    FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000
    FILE_ATTRIBUTE_DIRECTORY = 0x0010
    FILE_ATTRIBUTE_REPARSE_POINT = 0x0400
    INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value

    class _FILETIME(ctypes.Structure):
        _fields_ = [
            ("dwLowDateTime", wintypes.DWORD),
            ("dwHighDateTime", wintypes.DWORD),
        ]

    class _BY_HANDLE_FILE_INFORMATION(ctypes.Structure):
        _fields_ = [
            ("dwFileAttributes", wintypes.DWORD),
            ("ftCreationTime", _FILETIME),
            ("ftLastAccessTime", _FILETIME),
            ("ftLastWriteTime", _FILETIME),
            ("dwVolumeSerialNumber", wintypes.DWORD),
            ("nFileSizeHigh", wintypes.DWORD),
            ("nFileSizeLow", wintypes.DWORD),
            ("nNumberOfLinks", wintypes.DWORD),
            ("nFileIndexHigh", wintypes.DWORD),
            ("nFileIndexLow", wintypes.DWORD),
        ]

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.CreateFileW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_void_p,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.HANDLE,
    ]
    kernel32.CreateFileW.restype = wintypes.HANDLE
    kernel32.GetFileInformationByHandle.argtypes = [
        wintypes.HANDLE,
        ctypes.POINTER(_BY_HANDLE_FILE_INFORMATION),
    ]
    kernel32.GetFileInformationByHandle.restype = wintypes.BOOL
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.CloseHandle.restype = wintypes.BOOL

    handle = kernel32.CreateFileW(
        str(dir_path),
        FILE_LIST_DIRECTORY,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        None,
        OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
        None,
    )
    if handle is None or handle == 0 or handle == INVALID_HANDLE_VALUE:
        err = ctypes.get_last_error()
        raise SystemExit(
            f"failed to pin directory handle for {dir_path} (WinError {err})"
        )
    try:
        info = _BY_HANDLE_FILE_INFORMATION()
        if not kernel32.GetFileInformationByHandle(handle, ctypes.byref(info)):
            err = ctypes.get_last_error()
            raise SystemExit(
                f"failed to inspect pinned directory handle for {dir_path} (WinError {err})"
            )
        if info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT:
            raise SystemExit(
                f"refusing to use symlink/junction directory during atomic copy: {dir_path}"
            )
        if not (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY):
            raise SystemExit(
                f"pinned path is not a directory during atomic copy: {dir_path}"
            )
        yield int(handle)
    finally:
        kernel32.CloseHandle(handle)


def _supports_dir_fd_atomic_copy() -> bool:
    # CPython registers `os.rename` and `os.stat` (not `os.replace` / `os.lstat`)
    # in `os.supports_dir_fd` even though `os.replace(..., src_dir_fd=, dst_dir_fd=)`
    # and `os.stat(..., dir_fd=, follow_symlinks=False)` share those capabilities.
    return (
        os.name == "posix"
        and os.open in os.supports_dir_fd
        and os.rename in os.supports_dir_fd
        and os.stat in os.supports_dir_fd
        and os.stat in os.supports_follow_symlinks
        and os.unlink in os.supports_dir_fd
        and os.rmdir in os.supports_dir_fd
    )


def _atomic_copy_file(src: Path, dst: Path) -> None:
    """Copy `src` to `dst` through a pinned private 0700 staging dir and fd-based fchmod."""
    staged_name = f"{dst.name}.tmp"
    open_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    for opt_flag in ("O_BINARY", "O_NOFOLLOW", "O_CLOEXEC"):
        open_flags |= getattr(os, opt_flag, 0)

    if _supports_dir_fd_atomic_copy():
        dir_open_flags = os.O_RDONLY
        for opt_flag in ("O_DIRECTORY", "O_NOFOLLOW", "O_CLOEXEC"):
            dir_open_flags |= getattr(os, opt_flag, 0)
        try:
            dst_dir_fd = os.open(dst.parent, dir_open_flags)
        except OSError as exc:
            raise SystemExit(
                f"refusing to use destination parent directory {dst.parent}: {exc}"
            ) from exc
        stage_dir: Path | None = None
        stage_dir_fd: int | None = None
        try:
            dst_parent_st = os.fstat(dst_dir_fd)
            if not stat.S_ISDIR(dst_parent_st.st_mode):
                raise SystemExit(f"destination parent is not a directory: {dst.parent}")
            stage_dir = Path(
                tempfile.mkdtemp(dir=dst.parent, prefix=".cuesmith_cli_stage_")
            )
            stage_dir_fd = os.open(stage_dir.name, dir_open_flags, dir_fd=dst_dir_fd)
            stage_st = os.fstat(stage_dir_fd)
            if not stat.S_ISDIR(stage_st.st_mode):
                raise SystemExit(f"staging path is not a directory: {stage_dir}")
            geteuid = getattr(os, "geteuid", None)
            if geteuid is not None and stage_st.st_uid != geteuid():
                raise SystemExit(f"staging directory owner mismatch: {stage_dir}")
            if stat.S_IMODE(stage_st.st_mode) & 0o077:
                raise SystemExit(
                    f"staging directory permissions too permissive "
                    f"({oct(stat.S_IMODE(stage_st.st_mode))}): {stage_dir}"
                )

            with src.open("rb") as src_file:
                src_st = os.fstat(src_file.fileno())
                fd = os.open(staged_name, open_flags, 0o600, dir_fd=stage_dir_fd)
                try:
                    tmp_file = os.fdopen(fd, "wb")
                except BaseException:
                    os.close(fd)
                    raise
                with tmp_file:
                    shutil.copyfileobj(src_file, tmp_file)
                    tmp_file.flush()
                    fchmod = getattr(os, "fchmod", None)
                    if fchmod is not None:
                        fchmod(tmp_file.fileno(), stat.S_IMODE(src_st.st_mode) | 0o111)
                    os.fsync(tmp_file.fileno())

            try:
                dst_st = os.stat(dst.name, dir_fd=dst_dir_fd, follow_symlinks=False)
            except FileNotFoundError:
                dst_st = None
            if dst_st is not None:
                _validate_copy_target_stat(dst_st, dst)
            os.replace(
                staged_name,
                dst.name,
                src_dir_fd=stage_dir_fd,
                dst_dir_fd=dst_dir_fd,
            )
        finally:
            if stage_dir_fd is not None:
                try:
                    os.unlink(staged_name, dir_fd=stage_dir_fd)
                except OSError:
                    pass
                try:
                    os.close(stage_dir_fd)
                except OSError:
                    pass
            if stage_dir is not None:
                try:
                    os.rmdir(stage_dir.name, dir_fd=dst_dir_fd)
                except OSError:
                    pass
            try:
                os.close(dst_dir_fd)
            except OSError:
                pass
        return

    if os.name == "nt":
        with _pin_win32_dir_handle(dst.parent):
            stage_dir = Path(
                tempfile.mkdtemp(dir=dst.parent, prefix=".cuesmith_cli_stage_")
            )
            staged_path = stage_dir / staged_name
            try:
                with _pin_win32_dir_handle(stage_dir):
                    try:
                        with src.open("rb") as src_file:
                            src_st = os.fstat(src_file.fileno())
                            fd = os.open(staged_path, open_flags, 0o600)
                            try:
                                tmp_file = os.fdopen(fd, "wb")
                            except BaseException:
                                os.close(fd)
                                raise
                            with tmp_file:
                                shutil.copyfileobj(src_file, tmp_file)
                                tmp_file.flush()
                                fchmod = getattr(os, "fchmod", None)
                                if fchmod is not None:
                                    fchmod(
                                        tmp_file.fileno(),
                                        stat.S_IMODE(src_st.st_mode) | 0o111,
                                    )
                                os.fsync(tmp_file.fileno())
                        validate_copy_target(dst)
                        replace_with_inherited_acl(staged_path, dst)
                    finally:
                        try:
                            staged_path.unlink(missing_ok=True)
                        except OSError:
                            pass
            finally:
                try:
                    stage_dir.rmdir()
                except OSError:
                    pass
        return

    stage_dir = Path(tempfile.mkdtemp(dir=dst.parent, prefix=".cuesmith_cli_stage_"))
    staged_path = stage_dir / staged_name
    try:
        with src.open("rb") as src_file:
            src_st = os.fstat(src_file.fileno())
            fd = os.open(staged_path, open_flags, 0o600)
            try:
                tmp_file = os.fdopen(fd, "wb")
            except BaseException:
                os.close(fd)
                raise
            with tmp_file:
                shutil.copyfileobj(src_file, tmp_file)
                tmp_file.flush()
                fchmod = getattr(os, "fchmod", None)
                if fchmod is not None:
                    fchmod(tmp_file.fileno(), stat.S_IMODE(src_st.st_mode) | 0o111)
                os.fsync(tmp_file.fileno())
        validate_copy_target(dst)
        os.replace(staged_path, dst)
    finally:
        try:
            staged_path.unlink(missing_ok=True)
        except OSError:
            pass
        try:
            stage_dir.rmdir()
        except OSError:
            pass


def safe_copy_executable(src: Path, dst: Path) -> Path:
    abs_dst = Path(os.path.abspath(dst))
    validate_copy_target(abs_dst)
    validate_copy_parent(abs_dst.parent)
    abs_dst.parent.mkdir(parents=True, exist_ok=True)
    validate_copy_parent(abs_dst.parent)
    validate_copy_target(abs_dst)

    src_resolved = src.resolve()
    if abs_dst.exists():
        dest_resolved = abs_dst.resolve()
        if src_resolved == dest_resolved:
            if abs_dst.is_symlink() or _is_junction(abs_dst) or not abs_dst.is_file():
                raise SystemExit(
                    f"destination is not a regular non-symlink file: {abs_dst}"
                )
            return dest_resolved

    _atomic_copy_file(src_resolved, abs_dst)
    if abs_dst.is_symlink() or _is_junction(abs_dst) or not abs_dst.is_file():
        raise SystemExit(
            f"copied destination is not a regular non-symlink file: {abs_dst}"
        )
    return abs_dst.resolve()


def replace_with_inherited_acl(staged: Path, dst: Path) -> None:
    if os.name != "nt":
        os.replace(staged, dst)
        return

    from ctypes import wintypes

    before = staged.stat(follow_symlinks=False)
    if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1:
        raise SystemExit(f"invalid staging file: {staged}")

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)

    kernel32.CreateFileW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_void_p,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.HANDLE,
    ]
    kernel32.CreateFileW.restype = wintypes.HANDLE
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.CloseHandle.restype = wintypes.BOOL

    advapi32.InitializeAcl.argtypes = [
        ctypes.c_void_p,
        wintypes.DWORD,
        wintypes.DWORD,
    ]
    advapi32.InitializeAcl.restype = wintypes.BOOL
    advapi32.SetSecurityInfo.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
    ]
    advapi32.SetSecurityInfo.restype = wintypes.DWORD

    acl = ctypes.create_string_buffer(8)
    if not advapi32.InitializeAcl(acl, len(acl), 2):
        raise ctypes.WinError(ctypes.get_last_error())

    os.replace(staged, dst)

    handle = kernel32.CreateFileW(
        str(dst),
        0x00040000 | 0x00020000 | 0x80,
        0x00000001 | 0x00000002,
        None,
        3,
        0x00200000,
        None,
    )
    if handle in (None, 0, ctypes.c_void_p(-1).value):
        raise ctypes.WinError(ctypes.get_last_error())

    try:
        current = dst.stat(follow_symlinks=False)
        if (
            not os.path.samestat(before, current)
            or not stat.S_ISREG(current.st_mode)
            or current.st_nlink != 1
            or current.st_file_attributes & 0x400
        ):
            raise SystemExit(f"destination changed during Windows publication: {dst}")

        result = advapi32.SetSecurityInfo(
            handle,
            1,
            0x00000004 | 0x20000000,
            None,
            None,
            acl,
            None,
        )
        if result != 0:
            raise SystemExit(f"failed to inherit Windows ACL on {dst}: {result}")
    finally:
        kernel32.CloseHandle(handle)


def _detect_host_platform() -> str:
    sys_name = platform.system().lower()
    mach = platform.machine().lower()
    if sys_name == "windows":
        if mach in ("amd64", "x86_64", "x64"):
            return "windows-x86_64"
    elif sys_name == "linux":
        if mach in ("x86_64", "amd64"):
            return "linux-x86_64"
        if mach in ("aarch64", "arm64"):
            return "linux-arm64"
    elif sys_name == "darwin":
        if mach in ("arm64", "aarch64"):
            return "macos-arm64"
    return f"{sys_name}-{mach}"


def _parse_pe_imports(data: bytes) -> list[str]:
    """Pure-Python PE/PE32+ import DLL name extractor (zero external tools)."""
    if len(data) < 0x40 or data[:2] != b"MZ":
        return []
    pe_off = struct.unpack_from("<I", data, 0x3C)[0]
    if pe_off + 24 > len(data) or data[pe_off : pe_off + 4] != b"PE\x00\x00":
        return []
    num_sections = struct.unpack_from("<H", data, pe_off + 6)[0]
    opt_size = struct.unpack_from("<H", data, pe_off + 20)[0]
    opt_off = pe_off + 24
    if opt_off + opt_size > len(data) or opt_size < 2:
        return []
    opt_magic = struct.unpack_from("<H", data, opt_off)[0]
    if opt_magic != 0x20B or opt_size < 128:
        raise SystemExit("invalid PE32+ import directory header")

    directory_count = struct.unpack_from("<I", data, opt_off + 108)[0]
    if directory_count < 2 or directory_count > (opt_size - 112) // 8:
        raise SystemExit("invalid PE data directory count")

    dd_off = opt_off + 112
    import_rva, import_size = struct.unpack_from("<II", data, dd_off + 8)
    if import_rva == 0 or import_size < 20:
        raise SystemExit("PE executable lacks a usable import table")

    if directory_count > 13:
        delay_rva, delay_size = struct.unpack_from("<II", data, dd_off + 13 * 8)
        if delay_rva or delay_size:
            raise SystemExit("delay-loaded PE dependencies require separate inspection")

    sec_off = opt_off + opt_size
    if sec_off + num_sections * 40 > len(data):
        raise SystemExit("truncated PE sections")

    sections = []
    for index in range(num_sections):
        off = sec_off + index * 40
        _, va, raw_size, raw_ptr = struct.unpack_from("<IIII", data, off + 8)
        if raw_ptr + raw_size > len(data):
            raise SystemExit("invalid PE raw section range")
        sections.append((va, raw_size, raw_ptr))

    def file_range(rva: int, length: int) -> tuple[int, int]:
        for va, size, start in sections:
            if va <= rva and rva - va + length <= size:
                return start + rva - va, start + size
        raise SystemExit(f"unmapped PE RVA: 0x{rva:x}")

    table, _ = file_range(import_rva, import_size)
    imports = set()

    for offset in range(table, table + import_size - 19, 20):
        descriptor = struct.unpack_from("<IIIII", data, offset)
        if not any(descriptor):
            if not imports:
                raise SystemExit("empty PE import table")
            return sorted(imports)

        name_rva = descriptor[3]
        if not name_rva or not descriptor[4]:
            raise SystemExit("invalid PE import descriptor")

        name_off, limit = file_range(name_rva, 1)
        end = data.find(b"\x00", name_off, min(limit, name_off + 256))
        if end <= name_off:
            raise SystemExit("invalid PE DLL name")

        try:
            name = data[name_off:end].decode("ascii")
        except UnicodeDecodeError as exc:
            raise SystemExit("non-ASCII PE DLL name") from exc

        if not re.fullmatch(r"[A-Za-z0-9_.+-]+", name):
            raise SystemExit(f"invalid PE DLL name: {name!r}")
        imports.add(name)

    raise SystemExit("unterminated PE import table")


def inspect_native_binary_header(data: bytes, expected_platform: str) -> str:
    """Validate the supported executable format and CPU architecture."""
    if expected_platform == "windows-x86_64":
        if len(data) < 0x40 or data[:2] != b"MZ":
            raise SystemExit("windows-x86_64 binary missing MZ header")

        pe = struct.unpack_from("<I", data, 0x3C)[0]
        if (
            pe < 0x40
            or pe + 24 > len(data)
            or data[pe:pe + 4] != b"PE\x00\x00"
        ):
            raise SystemExit("windows-x86_64 binary missing PE signature")

        machine, sections = struct.unpack_from("<HH", data, pe + 4)
        optional_size, flags = struct.unpack_from("<HH", data, pe + 20)

        if machine != 0x8664:
            raise SystemExit(f"unexpected PE machine: 0x{machine:04x}")
        if not flags & 0x0002 or flags & 0x2000:
            raise SystemExit("PE must be an executable, not a DLL")
        if not 1 <= sections <= 96 or optional_size < 112:
            raise SystemExit("invalid PE section count or optional header")

        optional = pe + 24
        section_table = optional + optional_size
        if section_table + sections * 40 > len(data):
            raise SystemExit("truncated PE section table")
        if struct.unpack_from("<H", data, optional)[0] != 0x20B:
            raise SystemExit("expected PE32+ optional header")
        if struct.unpack_from("<I", data, optional + 16)[0] == 0:
            raise SystemExit("PE executable has no entry point")

        for index in range(sections):
            offset = section_table + index * 40
            size, start = struct.unpack_from("<II", data, offset + 16)
            if size and (start == 0 or start + size > len(data)):
                raise SystemExit("PE section extends beyond executable")

        return "pe-x86_64"

    if expected_platform in ("linux-x86_64", "linux-arm64"):
        if len(data) < 64 or data[:7] != b"\x7fELF\x02\x01\x01":
            raise SystemExit(f"{expected_platform} binary missing 64-bit ELF header")

        elf_type, machine, version = struct.unpack_from("<HHI", data, 16)
        entry, phoff = struct.unpack_from("<QQ", data, 24)
        ehsize, phentsize, phnum = struct.unpack_from("<HHH", data, 52)
        expected_machine = 62 if expected_platform == "linux-x86_64" else 183

        if machine != expected_machine:
            raise SystemExit(f"unexpected ELF e_machine: {machine}")
        if elf_type not in (2, 3) or version != 1 or entry == 0:
            raise SystemExit("ELF is not a supported executable")
        if (
            ehsize != 64
            or phentsize != 56
            or phnum == 0
            or phoff < 64
            or phoff + phnum * phentsize > len(data)
        ):
            raise SystemExit("invalid ELF program header table")

        executable_entry = False
        for index in range(phnum):
            off = phoff + index * phentsize
            kind, flags, start, vaddr, _, filesz, memsz, _ = struct.unpack_from(
                "<IIQQQQQQ", data, off
            )
            if start + filesz > len(data):
                raise SystemExit("ELF segment extends beyond executable")
            if kind == 1 and filesz > memsz:
                raise SystemExit("invalid ELF load segment")
            if kind == 1 and flags & 1 and vaddr <= entry < vaddr + filesz:
                executable_entry = True

        if not executable_entry:
            raise SystemExit("ELF entry point is not in executable file data")

        return "elf-x86_64" if machine == 62 else "elf-arm64"

    if expected_platform == "macos-arm64":
        if len(data) < 32:
            raise SystemExit("macos-arm64 binary too short for Mach-O header")

        magic, cpu, _, filetype, ncmds, sizeofcmds = struct.unpack_from(
            "<IIIIII", data, 0
        )
        if magic != 0xFEEDFACF:
            raise SystemExit("expected a thin 64-bit Mach-O executable")
        if cpu != 0x0100000C or filetype != 2:
            raise SystemExit("expected an arm64 Mach-O executable")
        if not ncmds or sizeofcmds > len(data) - 32:
            raise SystemExit("invalid Mach-O load command table")

        offset = 32
        end = 32 + sizeofcmds
        has_entry = False
        for _ in range(ncmds):
            if offset + 8 > end:
                raise SystemExit("truncated Mach-O load command")
            command, size = struct.unpack_from("<II", data, offset)
            if size < 8 or size % 8 or offset + size > end:
                raise SystemExit("invalid Mach-O load command size")
            if command == 0x80000028:
                if size < 24:
                    raise SystemExit("truncated LC_MAIN")
                entry = struct.unpack_from("<Q", data, offset + 8)[0]
                if not 0 < entry < len(data):
                    raise SystemExit("invalid Mach-O entry offset")
                has_entry = True
            offset += size

        if offset != end or not has_entry:
            raise SystemExit("missing or inconsistent Mach-O LC_MAIN")
        return "macho-arm64"

    raise SystemExit(f"unsupported platform for binary inspection: {expected_platform!r}")


def git_build_identity(root: Path) -> tuple[str, bool]:
    def read_git(*args: str) -> bytes:
        proc = subprocess.run(
            ["git", "--no-optional-locks", *args],
            cwd=root,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if proc.returncode != 0:
            raise SystemExit(
                f"git identity check failed: {proc.stderr.decode('utf-8', 'replace')}"
            )
        return proc.stdout

    commit = read_git("rev-parse", "--verify", "HEAD").decode("ascii").strip()
    if re.fullmatch(r"[0-9a-f]{40}", commit) is None:
        raise SystemExit(f"invalid git commit: {commit!r}")

    status = read_git(
        "status",
        "--porcelain=v1",
        "-z",
        "--untracked-files=all",
    )
    return commit, bool(status)


ALLOWED_LINUX_SYSTEM_LIB_RE = re.compile(
    r"^(?:"
    r"(?:libc|libm|libpthread|libdl|librt|libgcc_s|libatomic|libutil)\.so(?:\.[0-9]+)*"
    r"|ld-linux(?:-[a-z0-9_-]+)?\.so(?:\.[0-9]+)*"
    r"|linux-vdso\.so(?:\.[0-9]+)*"
    r")$"
)
LINUX_VIRTUAL_DSO_RE = re.compile(r"^linux-vdso\.so(?:\.[0-9]+)*$")
WINDOWS_DYNAMIC_CRT_RE = re.compile(
    r"(?i)^(?:ucrtbase|vcruntime\d+.*|msvcr\d+.*|api-ms-win-crt-[a-z0-9-]+)\.dll$"
)
ALLOWED_LINUX_LIB_DIR_PREFIXES: tuple[str, ...] = (
    "/lib/",
    "/lib64/",
    "/usr/lib/",
    "/usr/lib64/",
)
ALLOWED_MACOS_SYSTEM_LIB_PREFIXES: tuple[str, ...] = (
    "/usr/lib/",
    "/System/Library/",
)


def is_linux_virtual_dso(name: str) -> bool:
    return bool(name) and LINUX_VIRTUAL_DSO_RE.fullmatch(name) is not None


def is_windows_dynamic_crt_import(name: str) -> bool:
    return bool(name) and WINDOWS_DYNAMIC_CRT_RE.fullmatch(name) is not None


def is_allowed_linux_dynamic_import(name: str) -> bool:
    if not name or "/" in name or "\\" in name or "\x00" in name:
        return False
    if "tcc" in name.lower():
        return False
    return ALLOWED_LINUX_SYSTEM_LIB_RE.fullmatch(name) is not None


def is_allowed_macos_dynamic_import(path: str) -> bool:
    if not path or "\\" in path or "\x00" in path:
        return False
    if "tcc" in path.lower():
        return False
    if not path.startswith(ALLOWED_MACOS_SYSTEM_LIB_PREFIXES):
        return False
    if ".." in path.split("/"):
        return False
    return True


def _parse_readelf_dynamic(readelf_output: str) -> tuple[list[str], list[str]]:
    dynamic_imports = sorted(
        set(re.findall(r"Shared library:\s*\[([^\]]+)\]", readelf_output))
    )
    rpaths: set[str] = set()
    for line in readelf_output.splitlines():
        if re.search(r"\((?:RPATH|RUNPATH)\)", line):
            m = re.search(r"\[([^\]]*)\]", line)
            if not m:
                rpaths.add("<unparsed rpath/runpath>")
                continue
            raw_val = m.group(1)
            if not raw_val.strip():
                rpaths.add("<empty rpath/runpath>")
                continue
            for item in raw_val.split(":"):
                cleaned = item.strip()
                rpaths.add(cleaned if cleaned else "<empty rpath/runpath>")
    return dynamic_imports, sorted(rpaths)


def _parse_ldd_output(
    ldd_output: str,
) -> tuple[list[str], list[str], list[str]]:
    """Parse `ldd` output into (resolved_sonames, unresolved_entries, unexpected_entries)."""
    resolved: set[str] = set()
    unresolved: set[str] = set()
    unexpected: set[str] = set()

    for raw_line in ldd_output.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if "=>" in line:
            left, right = (part.strip() for part in line.split("=>", 1))
            if re.match(r"^not found\b", right):
                unresolved.add(left or line)
                continue
            if re.fullmatch(r"\(0x[0-9a-fA-F]+\)", right):
                # Older glibc `ldd` emits `linux-vdso.so.1 =>  (0x00007fff...)` without a path.
                # Only kernel virtual DSOs may omit a resolved filesystem path.
                if left and is_linux_virtual_dso(left):
                    resolved.add(left)
                else:
                    unresolved.add(line)
                continue
            path_part = re.sub(r"\s+\(0x[0-9a-fA-F]+\)\s*$", "", right).strip()
            if not path_part:
                unresolved.add(left or line)
                continue
            resolved.add(left)
            base_name = path_part.rsplit("/", 1)[-1]
            if (
                not is_allowed_linux_dynamic_import(left)
                or not path_part.startswith(ALLOWED_LINUX_LIB_DIR_PREFIXES)
                or ".." in path_part.split("/")
                or not is_allowed_linux_dynamic_import(base_name)
            ):
                unexpected.add(f"{left} => {path_part}")
            continue

        m_addr = re.match(r"^(\S+)\s+\(0x[0-9a-fA-F]+\)\s*$", line)
        if m_addr:
            token = m_addr.group(1)
            if token.startswith("/"):
                base_name = token.rsplit("/", 1)[-1]
                resolved.add(base_name)
                if (
                    not token.startswith(ALLOWED_LINUX_LIB_DIR_PREFIXES)
                    or ".." in token.split("/")
                    or not is_allowed_linux_dynamic_import(base_name)
                ):
                    unexpected.add(token)
            elif is_linux_virtual_dso(token):
                resolved.add(token)
            else:
                unresolved.add(line)
            continue

        unresolved.add(line)

    return sorted(resolved), sorted(unresolved), sorted(unexpected)


def _parse_otool_shared_libs(otool_output: str) -> tuple[list[str], list[str]]:
    libs: set[str] = set()
    for raw_line in otool_output.splitlines()[1:]:
        line = raw_line.strip()
        if not line:
            continue
        m = re.match(r"^(.+?)\s+\(compatibility version\b", line)
        if m:
            lib_path = m.group(1).strip()
        else:
            lib_path = line.split(" (", 1)[0].strip()
        if lib_path:
            libs.add(lib_path)
    dynamic_imports = sorted(libs)
    unexpected = sorted(
        lib for lib in dynamic_imports if not is_allowed_macos_dynamic_import(lib)
    )
    return dynamic_imports, unexpected


def _parse_otool_rpaths(otool_l_output: str) -> list[str]:
    rpaths: set[str] = set()
    in_rpath_cmd = False
    saw_path = False

    for raw_line in otool_l_output.splitlines():
        if re.match(r"^\s*(?:Load command|Section)\b", raw_line):
            if in_rpath_cmd and not saw_path:
                rpaths.add("<unparsed LC_RPATH>")
            in_rpath_cmd = False
            saw_path = False
            continue
        if re.match(r"^\s*cmd\s+LC_RPATH\b", raw_line):
            in_rpath_cmd = True
            saw_path = False
            continue
        if in_rpath_cmd:
            m = re.match(
                r"^\s*path\s+(.+?)(?:\s+\(offset\s+\d+\))?\s*$",
                raw_line,
            )
            if m:
                cleaned = m.group(1).strip()
                rpaths.add(cleaned or "<empty LC_RPATH>")
                saw_path = True

    if in_rpath_cmd and not saw_path:
        rpaths.add("<unparsed LC_RPATH>")
    return sorted(rpaths)


def _inspect_platform_dynamic_links(
    *,
    plat: str,
    binary_path: Path,
    raw: bytes,
    mode: str,
    root: Path,
    run_text,
) -> tuple[str, dict[str, Any]]:
    dynamic_imports: list[str] = []
    crt_by_object: dict[str, list[str]] = {}
    rpaths: list[str] = []
    unresolved_dynamic_imports: list[str] = []
    unexpected_dynamic_imports: list[str] = []
    crt_mode = "unknown"
    dynamic_linker_check = "unknown"
    c_compiler = "unknown"
    tinycc_linked = False

    if plat == "windows-x86_64":
        dynamic_linker_check = "pe-imports+msvc-defaultlib"
        dynamic_imports = _parse_pe_imports(raw)
        obj_dir = root / "_build" / "native" / mode / "build" / "cmd" / "cuesmith"
        objects = (
            obj_dir / "io_native.obj",
            obj_dir / "__moonbit_link_core__" / "cuesmith.obj",
        )

        for obj in objects:
            if not obj.is_file() or obj.is_symlink():
                raise SystemExit(f"missing expected native build object: {obj}")

            directives = {
                value.decode("ascii").upper().removesuffix(".LIB")
                for value in re.findall(
                    rb'(?i)[/-]DEFAULTLIB:"?([A-Z0-9_.+-]+)"?',
                    obj.read_bytes(),
                )
            }
            crt = sorted(
                directives & {"LIBCMT", "LIBCMTD", "MSVCRT", "MSVCRTD"}
            )
            crt_by_object[obj.relative_to(obj_dir).as_posix()] = crt

        if mode == "release" and any(
            libs != ["LIBCMT"] for libs in crt_by_object.values()
        ):
            raise SystemExit(f"unverified MSVC release CRT: {crt_by_object}")

        crt_mode = (
            "msvc-static-libcmt (/MT)"
            if all(libs == ["LIBCMT"] for libs in crt_by_object.values())
            else "msvc-development"
        )

        compiler_banner = run_text(["cl"])
        c_compiler = (
            compiler_banner.splitlines()[0]
            if compiler_banner
            else "MSVC (object directives; compiler version unavailable)"
        )
        tinycc_linked = any("tcc" in dll.lower() for dll in dynamic_imports)
        unexpected_dynamic_imports = sorted(
            dll for dll in dynamic_imports if is_windows_dynamic_crt_import(dll)
        )
        if mode == "release" and unexpected_dynamic_imports:
            raise SystemExit(
                f"dynamic Windows CRT conflicts with /MT release build: {unexpected_dynamic_imports}"
            )
    elif plat.startswith("linux-"):
        crt_mode = "system-dynamic-libc"
        dynamic_linker_check = "readelf+ldd"
        c_compiler = (run_text(["cc", "--version"]).splitlines() or ["unknown"])[0]
        relf = run_text(["readelf", "-d", str(binary_path)])
        dynamic_imports, rpaths = _parse_readelf_dynamic(relf)
        tinycc_linked = any("tcc" in lib.lower() for lib in dynamic_imports)

        ldd_out = run_text(["ldd", str(binary_path)])
        if mode == "release" and not ldd_out:
            raise SystemExit(
                f"ldd dynamic dependency verification failed or returned empty output for {binary_path}"
            )
        ldd_resolved, unresolved_dynamic_imports, ldd_unexpected = _parse_ldd_output(
            ldd_out
        )
        needed_unexpected = [
            lib for lib in dynamic_imports if not is_allowed_linux_dynamic_import(lib)
        ]
        unexpected_dynamic_imports = sorted(set(needed_unexpected) | set(ldd_unexpected))
        if ldd_out:
            resolved_set = set(ldd_resolved)
            missing_from_ldd = [
                lib
                for lib in dynamic_imports
                if lib not in resolved_set and lib not in unresolved_dynamic_imports
            ]
            unresolved_dynamic_imports = sorted(
                set(unresolved_dynamic_imports) | set(missing_from_ldd)
            )
    elif plat == "macos-arm64":
        crt_mode = "system-dynamic-libSystem"
        dynamic_linker_check = "otool-L+otool-l"
        c_compiler = (run_text(["cc", "--version"]).splitlines() or ["unknown"])[0]
        otool = run_text(["otool", "-L", str(binary_path)])
        dynamic_imports, unexpected_dynamic_imports = _parse_otool_shared_libs(otool)
        tinycc_linked = any("tcc" in lib.lower() for lib in dynamic_imports)

        otool_l = run_text(["otool", "-l", str(binary_path)])
        if mode == "release" and not otool_l:
            raise SystemExit(
                f"otool -l load-command inspection failed or returned empty output for {binary_path}"
            )
        rpaths = _parse_otool_rpaths(otool_l)

    if tinycc_linked:
        raise SystemExit(
            f"refusing to emit release manifest: TinyCC runtime detected in dynamic imports: {dynamic_imports}"
        )

    if mode == "release" and not dynamic_imports:
        raise SystemExit(
            f"missing dynamic dependency evidence for {plat}: {binary_path}"
        )

    if mode == "release" and plat.startswith("linux-"):
        if not any(name.startswith("libc.so") for name in dynamic_imports):
            raise SystemExit(f"expected dynamic Linux libc: {dynamic_imports}")
        if rpaths:
            raise SystemExit(
                f"refusing release binary with ELF RPATH/RUNPATH entries: {rpaths}"
            )
        if unresolved_dynamic_imports:
            raise SystemExit(
                f"unresolved Linux dynamic libraries reported by ldd: {unresolved_dynamic_imports}"
            )
        if unexpected_dynamic_imports:
            raise SystemExit(
                f"unexpected non-system Linux dynamic libraries: {unexpected_dynamic_imports}"
            )

    if mode == "release" and plat == "macos-arm64":
        if not any("libSystem" in name for name in dynamic_imports):
            raise SystemExit(f"expected macOS libSystem: {dynamic_imports}")
        if rpaths:
            raise SystemExit(
                f"refusing release binary with Mach-O LC_RPATH entries: {rpaths}"
            )
        if unexpected_dynamic_imports:
            raise SystemExit(
                f"unexpected non-system macOS dynamic libraries: {unexpected_dynamic_imports}"
            )

    link_inputs = {
        "crt_mode": crt_mode,
        "dynamic_linker_check": dynamic_linker_check,
        "dynamic_imports": dynamic_imports,
        "rpaths": rpaths,
        "unresolved_dynamic_imports": unresolved_dynamic_imports,
        "unexpected_dynamic_imports": unexpected_dynamic_imports,
        "tinycc_dynamic_dependency": False,
        "msvc_defaultlibs": (
            crt_by_object if plat == "windows-x86_64" else {}
        ),
    }
    return c_compiler, link_inputs


def _collect_build_manifest(
    root: Path,
    binary_path: Path,
    *,
    mode: str,
    build_cmd: list[str],
) -> dict[str, Any]:
    plat = _detect_host_platform()
    raw = binary_path.read_bytes()
    bin_format = inspect_native_binary_header(raw, plat)
    bin_sha256 = hashlib.sha256(raw).hexdigest()

    def _run_text(argv: list[str]) -> str:
        try:
            p = subprocess.run(
                argv,
                cwd=str(root),
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                env={**os.environ, "LC_ALL": "C"},
            )
            return p.stdout.strip() if p.returncode == 0 else ""
        except OSError:
            return ""

    git_commit, git_dirty = git_build_identity(root)
    moon_ver_all = [ln.strip() for ln in _run_text(["moon", "version", "--all"]).splitlines() if ln.strip()]

    moon_home = Path(os.environ.get("MOON_HOME", str(Path.home() / ".moon")))
    core_notice_path = moon_home / "lib" / "core" / "NOTICE"
    core_notice_sha = ""
    if core_notice_path.is_file():
        core_notice_sha = hashlib.sha256(
            core_notice_path.read_bytes().replace(b"\r\n", b"\n")
        ).hexdigest()

    c_compiler, link_inputs = _inspect_platform_dynamic_links(
        plat=plat,
        binary_path=binary_path,
        raw=raw,
        mode=mode,
        root=root,
        run_text=_run_text,
    )

    return {
        "schema_version": 1,
        "version": read_release_version(root),
        "git_commit": git_commit,
        "git_dirty": git_dirty,
        "mode": mode,
        "target": "native",
        "platform": plat,
        "binary_name": binary_path.name,
        "binary_sha256": bin_sha256,
        "binary_size": len(raw),
        "binary_format": bin_format,
        "build_command": build_cmd,
        "moon_version_all": moon_ver_all,
        "moon_core_notice_sha256": core_notice_sha,
        "c_compiler": c_compiler,
        "link_inputs": link_inputs,
        "built_at_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }


def _write_manifest_atomic(manifest_path: Path, data: dict[str, Any]) -> None:
    payload = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
    manifest_path = manifest_path.absolute()

    validate_copy_parent(manifest_path.parent)
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    validate_copy_parent(manifest_path.parent)
    validate_copy_target(manifest_path)

    fd, tmp_name = tempfile.mkstemp(
        dir=manifest_path.parent,
        prefix=f".{manifest_path.name}.",
        suffix=".tmp",
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as fp:
            fp.write(payload)
            fp.flush()
            if os.name == "posix":
                os.fchmod(fp.fileno(), 0o644)
            os.fsync(fp.fileno())

        validate_copy_target(manifest_path)
        if os.name == "nt":
            with _pin_win32_dir_handle(manifest_path.parent):
                os.replace(tmp_path, manifest_path)
        else:
            os.replace(tmp_path, manifest_path)
    finally:
        tmp_path.unlink(missing_ok=True)


def build_cli(
    debug: bool = False,
    out_path: Path | str | None = None,
    manifest_out: Path | str | None = None,
) -> Path:
    validated_out: Path | None = None
    if out_path is not None:
        validated_out = validate_out_path(out_path)
        validate_copy_parent(Path(os.path.abspath(validated_out)).parent)

    root = repo_root()
    mode = "debug" if debug else "release"
    target_bin = expected_binary_path(root, mode)
    candidates = candidate_binary_paths(root, mode)

    # Remove any prior output binary so this build is guaranteed to link a fresh
    # executable rather than silently reusing a stale artifact.
    for cand in candidates:
        if cand.exists():
            cand.unlink()

    identity_before = git_build_identity(root)
    build_start = time.time()
    cmd = ["moon", "build", "--target", "native"]
    if debug:
        cmd.append("--debug")
    else:
        cmd.append("--release")
    cmd.append("cmd/cuesmith")

    proc = subprocess.run(
        cmd,
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        if proc.stdout:
            sys.stderr.write(proc.stdout)
        if proc.stderr:
            sys.stderr.write(proc.stderr)
        raise SystemExit(f"moon build failed with exit code {proc.returncode}")

    produced_bin: Path | None = None
    for cand in candidates:
        if cand.is_file():
            produced_bin = cand
            break
    if produced_bin is None:
        checked = ", ".join(str(c) for c in candidates)
        raise SystemExit(
            f"expected native binary was not produced at any candidate path: {checked}"
        )

    mtime = produced_bin.stat().st_mtime
    # Allow 2 seconds of filesystem timestamp granularity slack.
    if mtime + 2.0 < build_start:
        raise SystemExit(
            f"binary at {produced_bin} appears stale "
            f"(mtime={mtime:.3f} < build_start={build_start:.3f})"
        )

    resolved = produced_bin.resolve()
    if validated_out is not None:
        final_bin = safe_copy_executable(resolved, validated_out)
    elif os.name != "nt" and resolved != target_bin.resolve():
        final_bin = safe_copy_executable(resolved, target_bin)
    else:
        final_bin = resolved

    manifest_path = (
        Path(manifest_out)
        if manifest_out is not None
        else Path(f"{final_bin}.build-manifest.json")
    )
    if manifest_path.resolve() == final_bin.resolve():
        raise SystemExit("build manifest must not overwrite the executable")

    validate_copy_parent(manifest_path.absolute().parent)
    validate_copy_target(manifest_path)

    manifest_data = _collect_build_manifest(root, final_bin, mode=mode, build_cmd=cmd)
    identity_after = (
        manifest_data["git_commit"],
        manifest_data["git_dirty"],
    )
    if identity_after != identity_before:
        raise SystemExit("Git source state changed during native build")

    _write_manifest_atomic(manifest_path, manifest_data)
    return final_bin


def _expect_system_exit(fn, *args, **kwargs) -> str:
    try:
        fn(*args, **kwargs)
    except SystemExit as exc:
        return str(exc)
    raise AssertionError(f"expected SystemExit from {fn.__name__}({args}, {kwargs})")


def run_self_tests() -> None:
    self_src = Path(__file__).read_text(encoding="utf-8")
    prod_src = self_src.split("def run_self_tests", 1)[0]
    assert "copymode" not in prod_src, "build_cli.py must never use shutil.copymode"
    assert "os.chmod(" not in prod_src, "build_cli.py must never use path-based os.chmod"

    root = repo_root()
    exp_rel = expected_binary_path(root, "release")
    expected_exe = "cuesmith.exe" if os.name == "nt" else "cuesmith"
    assert exp_rel == root / "_build" / "native" / "release" / "build" / "cmd" / "cuesmith" / expected_exe
    assert candidate_binary_paths(root, "release", is_windows=True) == (
        root / "_build" / "native" / "release" / "build" / "cmd" / "cuesmith" / "cuesmith.exe",
    )
    assert candidate_binary_paths(root, "release", is_windows=False) == (
        root / "_build" / "native" / "release" / "build" / "cmd" / "cuesmith" / "cuesmith",
        root / "_build" / "native" / "release" / "build" / "cmd" / "cuesmith" / "cuesmith.exe",
    )

    with tempfile.TemporaryDirectory(prefix="cuesmith_build_cli_test_") as td:
        tmp = Path(td)

        # 1. Directory & trailing-slash validation
        for bad in ("", "dir/", ".", "..", "sub/.", "sub/.."):
            _expect_system_exit(validate_out_path, bad, is_windows=False)
        for bad_win in ("dir\\", "C:", "C:\\", "sub\\."):
            _expect_system_exit(validate_out_path, bad_win, is_windows=True)

        existing_dir = tmp / "existing_dir"
        existing_dir.mkdir()
        _expect_system_exit(validate_out_path, existing_dir)

        src = tmp / expected_exe
        src_bytes = b"FAKE-CUESMITH-BINARY-PAYLOAD\n"
        src.write_bytes(src_bytes)
        if os.name == "posix":
            os.chmod(src, 0o640)

        # 2. Same-path skip when resolved == dest_resolved
        with unittest.mock.patch(
            f"{__name__}._atomic_copy_file",
            side_effect=AssertionError("same-path copy should be skipped"),
        ):
            skipped = safe_copy_executable(src, src)
        assert skipped == src.resolve()
        assert src.read_bytes() == src_bytes

        # 3. Symlink destination & symlink/junction parent rejection
        outside_file = tmp / "outside_target.bin"
        outside_bytes = b"OUTSIDE-DO-NOT-OVERWRITE\n"
        outside_file.write_bytes(outside_bytes)
        sym_dst = tmp / "sym_dst_bin"
        try:
            os.symlink(outside_file, sym_dst)
        except OSError as exc:
            if os.name == "nt" and getattr(exc, "winerror", None) == 1314:
                sym_dst = None
            else:
                raise
        if sym_dst is not None:
            _expect_system_exit(validate_out_path, sym_dst)
            _expect_system_exit(safe_copy_executable, src, sym_dst)
            assert outside_file.read_bytes() == outside_bytes

        outside_dir = tmp / "outside_dir"
        outside_dir.mkdir()
        sym_parent = tmp / "sym_parent"
        try:
            os.symlink(outside_dir, sym_parent, target_is_directory=True)
        except OSError as exc:
            if os.name == "nt" and getattr(exc, "winerror", None) == 1314:
                sym_parent = None
            else:
                raise
        if sym_parent is not None:
            _expect_system_exit(safe_copy_executable, src, sym_parent / expected_exe)
            _expect_system_exit(safe_copy_executable, src, sym_parent / "nested" / expected_exe)
            assert not (outside_dir / expected_exe).exists()

        if os.name == "nt":
            junction_parent = tmp / "junction_parent"
            j_proc = subprocess.run(
                ["cmd", "/c", "mklink", "/J", str(junction_parent), str(outside_dir)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            if j_proc.returncode == 0:
                def _enter_pin(p: Path) -> None:
                    with _pin_win32_dir_handle(p):
                        pass

                _expect_system_exit(_enter_pin, junction_parent)
                _expect_system_exit(safe_copy_executable, src, junction_parent / expected_exe)
                _expect_system_exit(
                    safe_copy_executable, src, junction_parent / "nested" / expected_exe
                )
                assert not (outside_dir / expected_exe).exists()

        # 4. Pre-existing hardlink replaced atomically with a new inode; original bytes intact
        hl_dir = tmp / "hardlink_out"
        hl_dir.mkdir()
        external_hl = tmp / "external_hardlink.bin"
        external_hl_bytes = b"EXTERNAL-HARDLINK-BYTES-INTACT\n"
        external_hl.write_bytes(external_hl_bytes)
        dst_hl = hl_dir / expected_exe
        os.link(external_hl, dst_hl)
        res_hl = safe_copy_executable(src, dst_hl)
        assert res_hl == dst_hl.resolve()
        assert external_hl.read_bytes() == external_hl_bytes, (
            "original hardlinked file bytes were mutated!"
        )
        assert dst_hl.read_bytes() == src_bytes
        assert not os.path.samefile(external_hl, dst_hl), (
            "destination was not replaced with a brand-new inode"
        )
        stray = list(hl_dir.glob(".cuesmith_cli_stage_*"))
        assert not stray, f"stray staging entries left behind: {stray}"

        # 5. POSIX supports_dir_fd probe (live on POSIX + mocked CPython capability matrix)
        cpython_posix_dir_fd = {os.open, os.rename, os.stat, os.unlink, os.rmdir}
        cpython_posix_follow = {os.stat}
        with (
            unittest.mock.patch.object(os, "name", "posix"),
            unittest.mock.patch.object(os, "supports_dir_fd", cpython_posix_dir_fd),
            unittest.mock.patch.object(os, "supports_follow_symlinks", cpython_posix_follow),
        ):
            assert _supports_dir_fd_atomic_copy() is True
        with (
            unittest.mock.patch.object(os, "name", "posix"),
            unittest.mock.patch.object(os, "supports_dir_fd", cpython_posix_dir_fd),
            unittest.mock.patch.object(os, "supports_follow_symlinks", set()),
        ):
            assert _supports_dir_fd_atomic_copy() is False
        if os.name == "posix":
            expected_dir_fd = (
                os.open in os.supports_dir_fd
                and os.rename in os.supports_dir_fd
                and os.stat in os.supports_dir_fd
                and os.stat in os.supports_follow_symlinks
                and os.unlink in os.supports_dir_fd
                and os.rmdir in os.supports_dir_fd
            )
            assert _supports_dir_fd_atomic_copy() == expected_dir_fd
            assert _supports_dir_fd_atomic_copy() is True

        # 6. Private staging dir, fd-based fchmod (mode | 0o111), and dir pinning
        pin_out = tmp / "pin_out"
        pin_out.mkdir()
        dst_pin = pin_out / expected_exe
        observed_stage_dirs: list[Path] = []
        observed_fchmod: list[tuple[int, int]] = []
        rename_blocked = False
        rmdir_blocked = False
        swapped_aside: Path | None = None
        decoy_dir_planted: Path | None = None
        real_mkdtemp = tempfile.mkdtemp
        real_fsync = os.fsync
        real_fchmod = getattr(os, "fchmod", None)

        def tracking_mkdtemp(*args, **kwargs):
            d = Path(real_mkdtemp(*args, **kwargs))
            observed_stage_dirs.append(d)
            return str(d)

        def tracking_fchmod(fd, mode):
            observed_fchmod.append((fd, mode))
            if real_fchmod is not None:
                real_fchmod(fd, mode)

        def tamper_stage_during_fsync(fd):
            nonlocal rename_blocked, rmdir_blocked, swapped_aside, decoy_dir_planted
            real_fsync(fd)
            assert len(observed_stage_dirs) == 1
            sdir = observed_stage_dirs[0]
            if os.name == "nt":
                try:
                    os.rename(sdir, pin_out / ".cuesmith_cli_hijacked")
                except OSError:
                    rename_blocked = True
                try:
                    sdir.rmdir()
                except OSError:
                    rmdir_blocked = True
            elif _supports_dir_fd_atomic_copy():
                swapped_aside = pin_out / ".cuesmith_cli_swapped_aside"
                os.rename(sdir, swapped_aside)
                sdir.mkdir(mode=0o700)
                decoy_dir_planted = sdir
                (sdir / f"{dst_pin.name}.tmp").write_bytes(b"DECOY-BINARY\n")

        with (
            unittest.mock.patch.object(tempfile, "mkdtemp", side_effect=tracking_mkdtemp),
            unittest.mock.patch.object(os, "fsync", side_effect=tamper_stage_during_fsync),
            unittest.mock.patch.object(os, "fchmod", side_effect=tracking_fchmod, create=True),
        ):
            safe_copy_executable(src, dst_pin)

        assert dst_pin.read_bytes() == src_bytes
        assert len(observed_stage_dirs) == 1
        assert observed_stage_dirs[0].name.startswith(".cuesmith_cli_stage_")
        assert len(observed_fchmod) == 1
        assert observed_fchmod[0][1] == (stat.S_IMODE(src.stat().st_mode) | 0o111)
        if decoy_dir_planted is None:
            assert not observed_stage_dirs[0].exists()
        if os.name == "nt":
            assert rename_blocked, "Windows pinned stage handle must block os.rename"
            assert rmdir_blocked, "Windows pinned stage handle must block rmdir"
            # Direct _pin_win32_dir_handle test on pin_out
            with _pin_win32_dir_handle(pin_out):
                blocked = False
                try:
                    os.rename(pin_out, tmp / "pin_out_renamed")
                except OSError:
                    blocked = True
                assert blocked, "Windows _pin_win32_dir_handle must block directory rename"
        elif _supports_dir_fd_atomic_copy():
            assert stat.S_IMODE(dst_pin.stat().st_mode) == 0o751
            assert swapped_aside is not None and swapped_aside.exists()
            assert list(swapped_aside.iterdir()) == [], (
                "dirfd cleanup must unlink staged file inside swapped-aside stage dir"
            )
            assert decoy_dir_planted is not None
            assert (decoy_dir_planted / f"{dst_pin.name}.tmp").read_bytes() == b"DECOY-BINARY\n"
            if swapped_aside is not None and swapped_aside.exists():
                shutil.rmtree(swapped_aside, ignore_errors=True)
            if decoy_dir_planted is not None and decoy_dir_planted.exists():
                shutil.rmtree(decoy_dir_planted, ignore_errors=True)

        # Clean untampered copy leaves zero staging directories behind
        clean_dir = tmp / "clean_stage_out"
        clean_dir.mkdir()
        clean_dst = clean_dir / expected_exe
        safe_copy_executable(src, clean_dst)
        assert clean_dst.read_bytes() == src_bytes
        assert list(clean_dir.glob(".cuesmith_cli_stage_*")) == []

        # 7. Offline Linux & macOS dynamic link hardening checks (RPATH/RUNPATH, ldd, LC_RPATH, non-system libs)
        fake_bin = tmp / "fake_release_bin"
        fake_bin.write_bytes(b"ELF-OR-MACHO-PLACEHOLDER")

        def _mock_runner(responses: dict[tuple[str, ...], str]):
            def _run(argv: list[str]) -> str:
                key = tuple(argv[:2])
                return responses.get(key, "")
            return _run

        valid_linux_readelf = (
            " 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]\n"
            " 0x0000000000000001 (NEEDED)             Shared library: [libm.so.6]\n"
        )
        valid_linux_ldd = (
            "\tlinux-vdso.so.1 (0x00007ffc12345000)\n"
            "\tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f0000100000)\n"
            "\tlibm.so.6 => /lib/x86_64-linux-gnu/libm.so.6 (0x00007f0000300000)\n"
            "\t/lib64/ld-linux-x86-64.so.2 (0x00007f0000500000)\n"
        )
        cc_str, lin_links = _inspect_platform_dynamic_links(
            plat="linux-x86_64",
            binary_path=fake_bin,
            raw=b"",
            mode="release",
            root=root,
            run_text=_mock_runner(
                {
                    ("cc", "--version"): "cc (Ubuntu 13.2.0) 13.2.0\n",
                    ("readelf", "-d"): valid_linux_readelf,
                    ("ldd", str(fake_bin)): valid_linux_ldd,
                }
            ),
        )
        assert "13.2.0" in cc_str
        assert lin_links["dynamic_linker_check"] == "readelf+ldd"
        assert lin_links["dynamic_imports"] == ["libc.so.6", "libm.so.6"]
        assert lin_links["rpaths"] == []
        assert lin_links["unresolved_dynamic_imports"] == []
        assert lin_links["unexpected_dynamic_imports"] == []

        valid_arm64_readelf = (
            " 0x0000000000000001 (NEEDED)             Shared library: [ld-linux-aarch64.so.1]\n"
            " 0x0000000000000001 (NEEDED)             Shared library: [libc.so.6]\n"
            " 0x0000000000000001 (NEEDED)             Shared library: [libm.so.6]\n"
        )
        valid_arm64_ldd = (
            "\tlinux-vdso.so.1 (0x0000ffff80000000)\n"
            "\tlibc.so.6 => /lib/aarch64-linux-gnu/libc.so.6 (0x0000ffff70000000)\n"
            "\tlibm.so.6 => /lib/aarch64-linux-gnu/libm.so.6 (0x0000ffff60000000)\n"
            "\t/lib/ld-linux-aarch64.so.1 (0x0000ffff90000000)\n"
        )
        _, arm_links = _inspect_platform_dynamic_links(
            plat="linux-arm64",
            binary_path=fake_bin,
            raw=b"",
            mode="release",
            root=root,
            run_text=_mock_runner(
                {
                    ("cc", "--version"): "cc (Ubuntu 13.2.0) 13.2.0\n",
                    ("readelf", "-d"): valid_arm64_readelf,
                    ("ldd", str(fake_bin)): valid_arm64_ldd,
                }
            ),
        )
        assert arm_links["dynamic_imports"] == ["ld-linux-aarch64.so.1", "libc.so.6", "libm.so.6"]

        valid_linux_ldd_vdso_arrow = (
            "\tlinux-vdso.so.1 =>  (0x00007ffc12345000)\n"
            "\tlibc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f0000100000)\n"
            "\tlibm.so.6 => /lib/x86_64-linux-gnu/libm.so.6 (0x00007f0000300000)\n"
            "\t/lib64/ld-linux-x86-64.so.2 (0x00007f0000500000)\n"
        )
        _, lin_vdso_links = _inspect_platform_dynamic_links(
            plat="linux-x86_64",
            binary_path=fake_bin,
            raw=b"",
            mode="release",
            root=root,
            run_text=_mock_runner(
                {
                    ("cc", "--version"): "cc (Ubuntu 13.2.0) 13.2.0\n",
                    ("readelf", "-d"): valid_linux_readelf,
                    ("ldd", str(fake_bin)): valid_linux_ldd_vdso_arrow,
                }
            ),
        )
        assert lin_vdso_links["unexpected_dynamic_imports"] == []
        assert lin_vdso_links["unresolved_dynamic_imports"] == []

        for label, bad_relf, bad_ldd, expected_err in (
            (
                "linux_rpath",
                valid_linux_readelf + " 0x000000000000000f (RPATH) Library rpath: [/home/runner/lib]\n",
                valid_linux_ldd,
                "RPATH/RUNPATH",
            ),
            (
                "linux_runpath",
                valid_linux_readelf + " 0x000000000000001d (RUNPATH) Library runpath: [$ORIGIN/../lib]\n",
                valid_linux_ldd,
                "RPATH/RUNPATH",
            ),
            (
                "linux_empty_runpath",
                valid_linux_readelf + " 0x000000000000001d (RUNPATH) Library runpath: []\n",
                valid_linux_ldd,
                "RPATH/RUNPATH",
            ),
            (
                "linux_ldd_not_found",
                valid_linux_readelf,
                valid_linux_ldd + "\tlibmissing.so.1 => not found\n",
                "unresolved Linux dynamic libraries",
            ),
            (
                "linux_ldd_pathless_arrow_libc",
                valid_linux_readelf,
                valid_linux_ldd.replace(
                    "libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f0000100000)",
                    "libc.so.6 =>  (0x00007fff12345000)",
                ),
                "unresolved Linux dynamic libraries",
            ),
            (
                "linux_ldd_pathless_bare_libm",
                valid_linux_readelf,
                valid_linux_ldd.replace(
                    "libm.so.6 => /lib/x86_64-linux-gnu/libm.so.6 (0x00007f0000300000)",
                    "libm.so.6 (0x00007fff12346000)",
                ),
                "unresolved Linux dynamic libraries",
            ),
            (
                "linux_ldd_pathless_bare_ld_aarch64",
                valid_arm64_readelf,
                valid_arm64_ldd.replace(
                    "/lib/ld-linux-aarch64.so.1 (0x0000ffff90000000)",
                    "ld-linux-aarch64.so.1 (0x0000ffff90000000)",
                ),
                "unresolved Linux dynamic libraries",
            ),
            (
                "linux_ldd_empty",
                valid_linux_readelf,
                "",
                "ldd dynamic dependency verification failed",
            ),
            (
                "linux_non_system_path",
                valid_linux_readelf,
                valid_linux_ldd.replace(
                    "/lib/x86_64-linux-gnu/libm.so.6", "/opt/custom/libm.so.6"
                ),
                "unexpected non-system Linux dynamic libraries",
            ),
            (
                "linux_non_system_needed",
                valid_linux_readelf + " 0x0000000000000001 (NEEDED) Shared library: [libfoo.so.1]\n",
                valid_linux_ldd + "\tlibfoo.so.1 => /usr/lib/x86_64-linux-gnu/libfoo.so.1 (0x00007f0000900000)\n",
                "unexpected non-system Linux dynamic libraries",
            ),
            (
                "linux_tinycc",
                valid_linux_readelf + " 0x0000000000000001 (NEEDED) Shared library: [libtcc.so.1]\n",
                valid_linux_ldd,
                "TinyCC",
            ),
        ):
            err = _expect_system_exit(
                _inspect_platform_dynamic_links,
                plat="linux-x86_64",
                binary_path=fake_bin,
                raw=b"",
                mode="release",
                root=root,
                run_text=_mock_runner(
                    {
                        ("cc", "--version"): "cc 13.2.0",
                        ("readelf", "-d"): bad_relf,
                        ("ldd", str(fake_bin)): bad_ldd,
                    }
                ),
            )
            assert expected_err in err, f"{label}: expected {expected_err!r} in {err!r}"

        valid_mac_otool_L = (
            f"{fake_bin}:\n"
            "\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1351.0.0)\n"
        )
        valid_mac_otool_l = (
            "Load command 0\n"
            "      cmd LC_SEGMENT_64\n"
            "  cmdsize 72\n"
            "Load command 1\n"
            "      cmd LC_LOAD_DYLIB\n"
            "  cmdsize 56\n"
            "     name /usr/lib/libSystem.B.dylib (offset 24)\n"
        )
        _, mac_links = _inspect_platform_dynamic_links(
            plat="macos-arm64",
            binary_path=fake_bin,
            raw=b"",
            mode="release",
            root=root,
            run_text=_mock_runner(
                {
                    ("cc", "--version"): "Apple clang version 16.0.0",
                    ("otool", "-L"): valid_mac_otool_L,
                    ("otool", "-l"): valid_mac_otool_l,
                }
            ),
        )
        assert mac_links["dynamic_linker_check"] == "otool-L+otool-l"
        assert mac_links["dynamic_imports"] == ["/usr/lib/libSystem.B.dylib"]
        assert mac_links["rpaths"] == []
        assert mac_links["unexpected_dynamic_imports"] == []

        for label, bad_L, bad_l, expected_err in (
            (
                "macos_lc_rpath",
                valid_mac_otool_L,
                valid_mac_otool_l
                + "Load command 2\n          cmd LC_RPATH\n      cmdsize 32\n"
                + "         path /opt/homebrew/lib (offset 12)\n",
                "LC_RPATH",
            ),
            (
                "macos_homebrew_dylib",
                valid_mac_otool_L
                + "\t/opt/homebrew/opt/foo/lib/libfoo.1.dylib (compatibility version 1.0.0, current version 1.0.0)\n",
                valid_mac_otool_l,
                "unexpected non-system macOS dynamic libraries",
            ),
            (
                "macos_at_rpath_dylib",
                valid_mac_otool_L
                + "\t@rpath/libbar.dylib (compatibility version 1.0.0, current version 1.0.0)\n",
                valid_mac_otool_l,
                "unexpected non-system macOS dynamic libraries",
            ),
            (
                "macos_usr_local_dylib",
                valid_mac_otool_L
                + "\t/usr/local/lib/libbaz.dylib (compatibility version 1.0.0, current version 1.0.0)\n",
                valid_mac_otool_l,
                "unexpected non-system macOS dynamic libraries",
            ),
            (
                "macos_otool_l_empty",
                valid_mac_otool_L,
                "",
                "otool -l load-command inspection failed",
            ),
            (
                "macos_tinycc",
                valid_mac_otool_L
                + "\t/usr/local/lib/libtcc.dylib (compatibility version 1.0.0, current version 1.0.0)\n",
                valid_mac_otool_l,
                "TinyCC",
            ),
        ):
            err = _expect_system_exit(
                _inspect_platform_dynamic_links,
                plat="macos-arm64",
                binary_path=fake_bin,
                raw=b"",
                mode="release",
                root=root,
                run_text=_mock_runner(
                    {
                        ("cc", "--version"): "Apple clang version 16.0.0",
                        ("otool", "-L"): bad_L,
                        ("otool", "-l"): bad_l,
                    }
                ),
            )
            assert expected_err in err, f"{label}: expected {expected_err!r} in {err!r}"

        # Windows dynamic CRT API Set classifier (N1)
        for bad_crt_dll in (
            "ucrtbase.dll",
            "VCRUNTIME140.dll",
            "msvcr120.dll",
            "api-ms-win-crt-runtime-l1-1-0.dll",
            "API-MS-WIN-CRT-STDIO-L1-1-0.DLL",
        ):
            assert is_windows_dynamic_crt_import(bad_crt_dll), bad_crt_dll
        for ok_sys_dll in (
            "KERNEL32.dll",
            "ADVAPI32.dll",
            "bcrypt.dll",
            "api-ms-win-core-synch-l1-2-0.dll",
            "api-ms-win-core-processthreads-l1-1-0.dll",
        ):
            assert not is_windows_dynamic_crt_import(ok_sys_dll), ok_sys_dll


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Build the CueSmith native CLI executable."
    )
    parser.add_argument(
        "--debug",
        action="store_true",
        help="Build in debug mode instead of release mode.",
    )
    parser.add_argument(
        "--out",
        type=str,
        default=None,
        help="Optional destination file path to copy the built executable.",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Print build metadata as JSON on stdout.",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run built-in atomic copy and path validation self-tests.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        run_self_tests()
        print("PASS: build_cli.py self-tests passed.")
        return 0

    binary = build_cli(debug=args.debug, out_path=args.out)
    if args.as_json:
        payload = {
            "binary": str(binary),
            "mode": "debug" if args.debug else "release",
            "platform": platform.system().lower(),
        }
        print(json.dumps(payload))
    else:
        print(str(binary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
