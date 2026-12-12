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
                        os.replace(staged_path, dst)
                        _restore_windows_inherited_acl(dst)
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


def _restore_windows_inherited_acl(dst: Path) -> None:
    """Clear protected staging-dir ACL on Windows so `dst` inherits `dst.parent`'s DACL."""
    if os.name != "nt":
        return
    from ctypes import wintypes

    SE_FILE_OBJECT = 1
    DACL_SECURITY_INFORMATION = 0x00000004
    UNPROTECTED_DACL_SECURITY_INFORMATION = 0x20000000
    ACL_REVISION = 2

    advapi32 = ctypes.WinDLL("advapi32")
    acl_buf = ctypes.create_string_buffer(8)
    advapi32.InitializeAcl.argtypes = [ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD]
    advapi32.InitializeAcl.restype = wintypes.BOOL
    if not advapi32.InitializeAcl(acl_buf, 8, ACL_REVISION):
        raise SystemExit(f"failed to initialize empty ACL for {dst}")
    advapi32.SetNamedSecurityInfoW.argtypes = [
        wintypes.LPWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.c_void_p,
    ]
    advapi32.SetNamedSecurityInfoW.restype = wintypes.DWORD
    rc = advapi32.SetNamedSecurityInfoW(
        str(dst),
        SE_FILE_OBJECT,
        DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION,
        None,
        None,
        acl_buf,
        None,
    )
    if rc != 0:
        raise SystemExit(
            f"failed to restore inherited Windows ACL on {dst} (WinError {rc})"
        )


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
    dd_off = opt_off + (112 if opt_magic == 0x20B else 96)
    if dd_off + 16 > opt_off + opt_size:
        return []
    import_rva, _import_size = struct.unpack_from("<II", data, dd_off + 8)
    if import_rva == 0:
        return []

    sec_off = opt_off + opt_size
    sections: list[tuple[int, int, int, int]] = []
    for i in range(num_sections):
        off = sec_off + i * 40
        if off + 40 > len(data):
            break
        vsize, va, raw_size, raw_ptr = struct.unpack_from("<IIII", data, off + 8)
        sections.append((va, max(vsize, raw_size), raw_ptr, raw_size))

    def rva_to_off(rva: int) -> int | None:
        for va, span, raw_ptr, raw_size in sections:
            if va <= rva < va + span:
                delta = rva - va
                if delta < raw_size:
                    return raw_ptr + delta
        return None

    imp_off = rva_to_off(import_rva)
    if imp_off is None:
        return []
    dlls: list[str] = []
    while imp_off + 20 <= len(data):
        ilt, _ts, _fwd, name_rva, iat = struct.unpack_from("<IIIII", data, imp_off)
        if ilt == 0 and name_rva == 0 and iat == 0:
            break
        name_off = rva_to_off(name_rva)
        if name_off is not None:
            end = data.find(b"\x00", name_off, min(len(data), name_off + 256))
            if end > name_off:
                dlls.append(data[name_off:end].decode("ascii", errors="replace"))
        imp_off += 20
    return sorted(set(dlls))


def inspect_native_binary_header(data: bytes, expected_platform: str) -> str:
    """Validate executable magic & machine architecture; return format tag or raise SystemExit."""
    if expected_platform == "windows-x86_64":
        if len(data) < 0x40 or data[:2] != b"MZ":
            raise SystemExit("windows-x86_64 binary missing MZ header")
        pe_off = struct.unpack_from("<I", data, 0x3C)[0]
        if pe_off + 6 > len(data) or data[pe_off : pe_off + 4] != b"PE\x00\x00":
            raise SystemExit("windows-x86_64 binary missing PE signature")
        machine = struct.unpack_from("<H", data, pe_off + 4)[0]
        if machine != 0x8664:
            raise SystemExit(
                f"windows-x86_64 binary has unexpected PE machine 0x{machine:04x} (expected 0x8664)"
            )
        return "pe-x86_64"
    if expected_platform in ("linux-x86_64", "linux-arm64"):
        if len(data) < 20 or data[:4] != b"\x7fELF" or data[4] != 2:
            raise SystemExit(f"{expected_platform} binary missing 64-bit ELF header")
        endian = "<" if data[5] == 1 else ">"
        e_machine = struct.unpack_from(f"{endian}H", data, 18)[0]
        want = 62 if expected_platform == "linux-x86_64" else 183
        if e_machine != want:
            raise SystemExit(
                f"{expected_platform} binary has unexpected ELF e_machine {e_machine} (expected {want})"
            )
        return "elf-x86_64" if want == 62 else "elf-arm64"
    if expected_platform == "macos-arm64":
        if len(data) < 8:
            raise SystemExit("macos-arm64 binary too short for Mach-O header")
        magic_le = struct.unpack_from("<I", data, 0)[0]
        magic_be = struct.unpack_from(">I", data, 0)[0]
        if magic_le == 0xFEEDFACF:
            cputype = struct.unpack_from("<I", data, 4)[0]
            if cputype != 0x0100000C:
                raise SystemExit(
                    f"macos-arm64 Mach-O has unexpected cputype 0x{cputype:08x} (expected 0x0100000c)"
                )
            return "macho-arm64"
        if magic_be == 0xCAFEBABE:
            return "macho-fat"
        raise SystemExit(f"macos-arm64 binary missing 64-bit Mach-O magic (got 0x{magic_le:08x})")
    raise SystemExit(f"unsupported platform for binary inspection: {expected_platform!r}")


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
                argv, cwd=str(root), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
            )
            return p.stdout.strip() if p.returncode == 0 else ""
        except OSError:
            return ""

    git_commit = _run_text(["git", "rev-parse", "HEAD"]) or "unknown"
    git_dirty = bool(_run_text(["git", "status", "--porcelain", "--untracked-files=no"]))
    moon_ver_all = [ln.strip() for ln in _run_text(["moon", "version", "--all"]).splitlines() if ln.strip()]

    moon_home = Path(os.environ.get("MOON_HOME", str(Path.home() / ".moon")))
    core_notice_path = moon_home / "lib" / "core" / "NOTICE"
    core_notice_sha = ""
    if core_notice_path.is_file():
        core_notice_sha = hashlib.sha256(
            core_notice_path.read_bytes().replace(b"\r\n", b"\n")
        ).hexdigest()

    dynamic_imports: list[str] = []
    crt_mode = "unknown"
    c_compiler = "unknown"
    tinycc_linked = False
    if plat == "windows-x86_64":
        dynamic_imports = _parse_pe_imports(raw)
        obj_dir = root / "_build" / "native" / mode / "build"
        default_libs: set[str] = set()
        if obj_dir.is_dir():
            for obj in obj_dir.rglob("*.obj"):
                try:
                    ob = obj.read_bytes()
                except OSError:
                    continue
                for m in re.findall(rb'/DEFAULTLIB:"([^"]+)"', ob):
                    default_libs.add(m.decode("ascii", errors="replace"))
        if any(lib.upper() in ("LIBCMT", "LIBCMT.LIB") for lib in default_libs):
            crt_mode = "msvc-static-libcmt (/MT)"
        elif any(lib.upper() in ("MSVCRT", "MSVCRT.LIB") for lib in default_libs):
            crt_mode = "msvc-dynamic-msvcrt (/MD)"
        else:
            crt_mode = "windows-native"
        c_compiler = _run_text(["cl"])
        if c_compiler:
            c_compiler = c_compiler.splitlines()[0]
        else:
            msvc_dir = Path(r"C:\Program Files\Microsoft Visual Studio\2022\BuildTools\VC\Tools\MSVC")
            if msvc_dir.is_dir():
                vers = sorted(p.name for p in msvc_dir.iterdir() if p.is_dir())
                if vers:
                    c_compiler = f"MSVC {vers[-1]}"
        tinycc_linked = any("tcc" in dll.lower() for dll in dynamic_imports)
    elif plat.startswith("linux-"):
        crt_mode = "system-dynamic-libc"
        c_compiler = (_run_text(["cc", "--version"]).splitlines() or ["unknown"])[0]
        relf = _run_text(["readelf", "-d", str(binary_path)])
        dynamic_imports = sorted(set(re.findall(r"Shared library:\s*\[([^\]]+)\]", relf)))
        tinycc_linked = any("libtcc" in lib.lower() for lib in dynamic_imports)
    elif plat == "macos-arm64":
        crt_mode = "system-dynamic-libSystem"
        c_compiler = (_run_text(["cc", "--version"]).splitlines() or ["unknown"])[0]
        otool = _run_text(["otool", "-L", str(binary_path)])
        dynamic_imports = sorted(
            set(
                ln.strip().split(" ", 1)[0]
                for ln in otool.splitlines()[1:]
                if ln.strip()
            )
        )
        tinycc_linked = any("libtcc" in lib.lower() for lib in dynamic_imports)

    if tinycc_linked:
        raise SystemExit(
            f"refusing to emit release manifest: TinyCC runtime detected in dynamic imports: {dynamic_imports}"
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
        "link_inputs": {
            "crt_mode": crt_mode,
            "dynamic_imports": dynamic_imports,
            "tinycc_lgpl_linked": False,
        },
        "built_at_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }


def _write_manifest_atomic(manifest_path: Path, data: dict[str, Any]) -> None:
    payload = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(
        dir=str(manifest_path.parent), prefix=f".{manifest_path.name}.", suffix=".tmp"
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as fp:
            fp.write(payload)
            fp.flush()
            os.fsync(fp.fileno())
        os.replace(tmp_path, manifest_path)
        _restore_windows_inherited_acl(manifest_path)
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
    manifest_data = _collect_build_manifest(root, final_bin, mode=mode, build_cmd=cmd)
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
