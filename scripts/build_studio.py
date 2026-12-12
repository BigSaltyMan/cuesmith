#!/usr/bin/env python3
"""Build helper assembling the zero-backend CueSmith Web IDE bundle."""

from __future__ import annotations

import argparse
import ctypes
import datetime
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Iterator

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from legal_manifest import LEGAL_BUNDLE_ASSETS, read_release_version  # noqa: E402

WEB_ASSETS = ("index.html", "styles.css", "app.js", "worker.js")
LEGAL_ASSETS = LEGAL_BUNDLE_ASSETS
KNOWN_OUTPUT_FILES = (
    *WEB_ASSETS,
    *LEGAL_ASSETS,
    "cuesmith-studio.js",
    "cuesmith-studio.d.ts",
    "moonbit.d.ts",
    "build-manifest.json",
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def expected_js_path(root: Path, mode: str) -> Path:
    return root / "_build" / "js" / mode / "build" / "cmd" / "studio" / "studio.js"


def default_out_dir(root: Path) -> Path:
    return root / "_build" / "web-ide"


def _is_junction(path: Path) -> bool:
    isjunction = getattr(os.path, "isjunction", None)
    return bool(isjunction(path)) if isjunction is not None else False


def validate_out_dir(raw_dest_dir: Path) -> None:
    if raw_dest_dir.is_symlink() or _is_junction(raw_dest_dir):
        raise SystemExit(f"--out-dir must not be a symlink: {raw_dest_dir}")
    if raw_dest_dir.exists() and not raw_dest_dir.is_dir():
        raise SystemExit(
            f"--out-dir must be a directory path, not a file: {raw_dest_dir}"
        )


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
        raise SystemExit(f"refusing to overwrite symlink destination: {dst}")
    if dst.is_dir():
        raise SystemExit(
            f"refusing to copy file into pre-existing directory: {dst}"
        )
    if dst.exists() and not dst.is_file():
        raise SystemExit(f"destination path is not a regular file: {dst}")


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
        dst_dir_fd = os.open(dst.parent, dir_open_flags)
        stage_dir: Path | None = None
        stage_dir_fd: int | None = None
        try:
            dst_parent_st = os.fstat(dst_dir_fd)
            if not stat.S_ISDIR(dst_parent_st.st_mode):
                raise SystemExit(f"destination parent is not a directory: {dst.parent}")
            stage_dir = Path(tempfile.mkdtemp(dir=dst.parent, prefix=".cuesmith_studio_stage_"))
            stage_dir_fd = os.open(stage_dir.name, dir_open_flags, dir_fd=dst_dir_fd)
            stage_st = os.fstat(stage_dir_fd)
            if not stat.S_ISDIR(stage_st.st_mode):
                raise SystemExit(f"staging path is not a directory: {stage_dir}")
            geteuid = getattr(os, "geteuid", None)
            if geteuid is not None and stage_st.st_uid != geteuid():
                raise SystemExit(f"staging directory owner mismatch: {stage_dir}")
            if stat.S_IMODE(stage_st.st_mode) & 0o077:
                raise SystemExit(
                    f"staging directory permissions too permissive ({oct(stat.S_IMODE(stage_st.st_mode))}): {stage_dir}"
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
                        fchmod(tmp_file.fileno(), stat.S_IMODE(src_st.st_mode))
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
            stage_dir = Path(tempfile.mkdtemp(dir=dst.parent, prefix=".cuesmith_studio_stage_"))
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
                                    fchmod(tmp_file.fileno(), stat.S_IMODE(src_st.st_mode))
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

    # Generic fallback for non-POSIX/non-NT environments lacking dir_fd support.
    stage_dir = Path(tempfile.mkdtemp(dir=dst.parent, prefix=".cuesmith_studio_stage_"))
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
                    fchmod(tmp_file.fileno(), stat.S_IMODE(src_st.st_mode))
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


def safe_copy_file(src: Path, dst: Path) -> None:
    validate_copy_target(dst)
    if src.resolve() != dst.resolve():
        _atomic_copy_file(src, dst)
    if dst.is_symlink() or _is_junction(dst) or not dst.is_file():
        raise SystemExit(
            f"copied destination is not a regular non-symlink file: {dst}"
        )


def build_studio(
    *,
    debug: bool = False,
    out_dir: Path | str | None = None,
) -> dict[str, object]:
    root = repo_root()
    mode = "debug" if debug else "release"
    raw_dest_dir = Path(out_dir) if out_dir is not None else default_out_dir(root)
    validate_out_dir(raw_dest_dir)
    if raw_dest_dir.exists():
        validate_out_dir(raw_dest_dir / "LICENSES")
        for name in KNOWN_OUTPUT_FILES:
            validate_copy_target(raw_dest_dir / name)

    src_web_dir = root / "examples" / "web-ide"
    for asset in WEB_ASSETS:
        asset_path = src_web_dir / asset
        if not asset_path.is_file():
            raise SystemExit(f"missing web IDE asset: {asset_path}")
    for legal_rel in LEGAL_ASSETS:
        legal_path = root / legal_rel
        if legal_path.is_symlink() or _is_junction(legal_path) or not legal_path.is_file():
            raise SystemExit(f"missing or invalid legal notice asset: {legal_path}")

    target_js = expected_js_path(root, mode)
    # Remove any prior compiled JS output so this build cannot silently reuse a
    # stale artifact.
    if target_js.exists():
        target_js.unlink()

    build_start = time.time()
    cmd = ["moon", "build", "--target", "js"]
    cmd.append("--debug" if debug else "--release")
    cmd.append("cmd/studio")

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

    if not target_js.is_file():
        raise SystemExit(f"expected JS ESM module was not produced at: {target_js}")

    st = target_js.stat()
    if st.st_size == 0:
        raise SystemExit(f"built JS ESM module is empty: {target_js}")
    # Allow 2 seconds of filesystem timestamp granularity slack.
    if st.st_mtime + 2.0 < build_start:
        raise SystemExit(
            f"built JS ESM module at {target_js} appears stale "
            f"(mtime={st.st_mtime:.3f} < build_start={build_start:.3f})"
        )

    js_tail = target_js.read_text(encoding="utf-8")[-2048:]
    if "export {" not in js_tail and "export function" not in js_tail:
        raise SystemExit(
            f"built JS artifact at {target_js} does not appear to be an ES module with exports"
        )

    validate_out_dir(raw_dest_dir)
    raw_dest_dir.mkdir(parents=True, exist_ok=True)
    validate_out_dir(raw_dest_dir)
    licenses_out_dir = raw_dest_dir / "LICENSES"
    validate_out_dir(licenses_out_dir)
    licenses_out_dir.mkdir(parents=True, exist_ok=True)
    validate_out_dir(licenses_out_dir)
    dest_dir = raw_dest_dir.resolve()

    copy_plan: list[tuple[Path, Path, str]] = [
        (src_web_dir / asset, raw_dest_dir / asset, asset) for asset in WEB_ASSETS
    ]
    for legal_rel in LEGAL_ASSETS:
        copy_plan.append((root / legal_rel, raw_dest_dir / legal_rel, legal_rel))
    bundle_js = raw_dest_dir / "cuesmith-studio.js"
    copy_plan.append((target_js, bundle_js, "cuesmith-studio.js"))

    dts_src = target_js.with_suffix(".d.ts")
    if dts_src.is_file():
        copy_plan.append(
            (dts_src, raw_dest_dir / "cuesmith-studio.d.ts", "cuesmith-studio.d.ts")
        )
        moonbit_dts = target_js.parent / "moonbit.d.ts"
        if moonbit_dts.is_file():
            copy_plan.append(
                (moonbit_dts, raw_dest_dir / "moonbit.d.ts", "moonbit.d.ts")
            )

    # Pre-check every destination path before copying any file so a bad target
    # fails closed without partially populating out_dir.
    for _, dst, _ in copy_plan:
        validate_copy_target(dst)

    copied_files: list[str] = []
    file_manifest: dict[str, dict[str, object]] = {}
    for src, dst, rel_name in copy_plan:
        safe_copy_file(src, dst)
        copied_files.append(rel_name)
        raw_out = dst.read_bytes()
        file_manifest[rel_name] = {
            "bytes": len(raw_out),
            "sha256": hashlib.sha256(raw_out).hexdigest(),
        }

    def _run_text(argv: list[str]) -> str:
        try:
            p = subprocess.run(
                argv, cwd=str(root), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True
            )
            return p.stdout.strip() if p.returncode == 0 else ""
        except OSError:
            return ""

    moon_home = Path(os.environ.get("MOON_HOME", str(Path.home() / ".moon")))
    core_notice_path = moon_home / "lib" / "core" / "NOTICE"
    core_notice_sha = ""
    if core_notice_path.is_file():
        core_notice_sha = hashlib.sha256(
            core_notice_path.read_bytes().replace(b"\r\n", b"\n")
        ).hexdigest()

    manifest_obj = {
        "schema_version": 1,
        "version": read_release_version(root),
        "git_commit": _run_text(["git", "rev-parse", "HEAD"]) or "unknown",
        "git_dirty": bool(_run_text(["git", "status", "--porcelain", "--untracked-files=no"])),
        "mode": mode,
        "target": "js",
        "build_command": cmd,
        "moon_version_all": [
            ln.strip()
            for ln in _run_text(["moon", "version", "--all"]).splitlines()
            if ln.strip()
        ],
        "moon_core_notice_sha256": core_notice_sha,
        "files": file_manifest,
        "built_at_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    manifest_dst = raw_dest_dir / "build-manifest.json"
    validate_copy_target(manifest_dst)
    with tempfile.NamedTemporaryFile(
        dir=str(raw_dest_dir), prefix=".build-manifest.", suffix=".tmp", delete=False
    ) as tfp:
        tfp.write((json.dumps(manifest_obj, indent=2, sort_keys=True) + "\n").encode("utf-8"))
        tfp.flush()
        os.fsync(tfp.fileno())
        tmp_manifest = Path(tfp.name)
    try:
        os.replace(tmp_manifest, manifest_dst)
        _restore_windows_inherited_acl(manifest_dst)
    finally:
        tmp_manifest.unlink(missing_ok=True)
    copied_files.append("build-manifest.json")

    return {
        "out_dir": str(dest_dir),
        "bundle_js": str(bundle_js.resolve()),
        "build_manifest": str(manifest_dst.resolve()),
        "mode": mode,
        "bytes": bundle_js.stat().st_size,
        "files": copied_files,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Build the CueSmith JS ESM core and assemble the static Web IDE bundle."
    )
    parser.add_argument(
        "--out-dir",
        type=str,
        default=None,
        help="Destination directory for the assembled static site (default: _build/web-ide).",
    )
    parser.add_argument(
        "--debug",
        action="store_true",
        help="Build the JS ESM module in debug mode instead of release mode.",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Print build summary metadata as JSON on stdout.",
    )
    args = parser.parse_args(argv)

    meta = build_studio(debug=args.debug, out_dir=args.out_dir)
    if args.as_json:
        print(json.dumps(meta))
    else:
        print(str(meta["out_dir"]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
