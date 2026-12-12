#!/usr/bin/env python3
"""Install the pinned MoonBit toolchain with cryptographic SHA-256 verification.

Used by GitHub Actions release and Pages workflows so every distributed native
CLI binary and Web IDE JS bundle is compiled by the exact same verified
toolchain version and `moonbitlang/core` archive recorded in `legal_manifest.py`.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import os
import platform as py_platform
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from legal_manifest import (  # noqa: E402
    PINNED_MOONBIT_ARCHIVE_SHA256,
    PINNED_MOONBIT_VERSION,
    REQUIRED_LICENSE_SHA256,
)


def detect_moonbit_target() -> tuple[str, str]:
    sys_name = py_platform.system().lower()
    mach = py_platform.machine().lower()
    if sys_name == "windows":
        if mach in ("amd64", "x86_64", "x64"):
            return "windows-x86_64", "zip"
        raise SystemExit(f"unsupported Windows architecture: {mach!r}")
    if sys_name == "linux":
        if mach in ("x86_64", "amd64"):
            return "linux-x86_64", "tar.gz"
        if mach in ("aarch64", "arm64"):
            return "linux-aarch64", "tar.gz"
        raise SystemExit(f"unsupported Linux architecture: {mach!r}")
    if sys_name == "darwin":
        if mach in ("arm64", "aarch64"):
            return "darwin-aarch64", "tar.gz"
        raise SystemExit(f"unsupported macOS architecture: {mach!r}")
    raise SystemExit(f"unsupported OS: {sys_name!r}")


def _assert_within_dir(dest_resolved: Path, candidate: Path, raw_name: str) -> Path:
    resolved = candidate.resolve()
    try:
        resolved.relative_to(dest_resolved)
    except ValueError as exc:
        raise SystemExit(f"archive entry escapes target dir: {raw_name!r}") from exc
    return resolved


def download_and_verify(url: str, dest: Path, expected_sha256: str) -> None:
    req = urllib.request.Request(url, headers={"User-Agent": "cuesmith-ci/1.0"})
    h = hashlib.sha256()
    with urllib.request.urlopen(req, timeout=180) as resp:
        if resp.status != 200:
            raise SystemExit(f"HTTP {resp.status} downloading {url}")
        with dest.open("wb") as fp:
            while True:
                chunk = resp.read(1024 * 1024)
                if not chunk:
                    break
                fp.write(chunk)
                h.update(chunk)
    actual = h.hexdigest()
    if actual != expected_sha256:
        dest.unlink(missing_ok=True)
        raise SystemExit(
            f"SHA-256 mismatch for {url}: expected {expected_sha256}, got {actual}"
        )


def safe_extract_tar(
    archive: Path,
    dest_dir: Path,
    *,
    allow_internal_symlinks: bool = False,
) -> None:
    dest_resolved = dest_dir.resolve()
    deferred_symlinks: list[tuple[Path, str, Path]] = []
    with tarfile.open(archive, "r:gz") as tf:
        members = tf.getmembers()
        for member in members:
            if "\x00" in member.name or Path(member.name).is_absolute():
                raise SystemExit(f"unsafe tar entry path: {member.name!r}")
            target = _assert_within_dir(dest_resolved, dest_resolved / member.name, member.name)
            if member.islnk():
                raise SystemExit(f"refusing hardlink in toolchain tar: {member.name!r}")
            if member.issym():
                if not allow_internal_symlinks:
                    raise SystemExit(
                        f"refusing symlink in toolchain tar: {member.name!r} -> {member.linkname!r}"
                    )
                if "\x00" in member.linkname or Path(member.linkname).is_absolute():
                    raise SystemExit(
                        f"refusing absolute/unsafe symlink target: {member.name!r} -> {member.linkname!r}"
                    )
                link_resolved = _assert_within_dir(
                    dest_resolved,
                    target.parent / member.linkname,
                    f"{member.name} -> {member.linkname}",
                )
                deferred_symlinks.append((target, member.linkname, link_resolved))
                continue
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            if not member.isreg():
                raise SystemExit(f"refusing special tar entry: {member.name!r}")
            target.parent.mkdir(parents=True, exist_ok=True)
            src_fp = tf.extractfile(member)
            if src_fp is None:
                raise SystemExit(f"failed to extract tar member: {member.name!r}")
            with src_fp, target.open("wb") as dst_fp:
                shutil.copyfileobj(src_fp, dst_fp)
            if os.name == "posix":
                os.chmod(target, stat.S_IMODE(member.mode))

    for link_path, link_target, resolved_target in deferred_symlinks:
        link_path.parent.mkdir(parents=True, exist_ok=True)
        if link_path.exists() or link_path.is_symlink():
            link_path.unlink()
        try:
            os.symlink(link_target, link_path)
        except OSError:
            if resolved_target.is_file():
                shutil.copyfile(resolved_target, link_path)
            else:
                raise


def safe_extract_zip(archive: Path, dest_dir: Path) -> None:
    dest_resolved = dest_dir.resolve()
    with zipfile.ZipFile(archive, "r") as zf:
        for info in zf.infolist():
            if "\x00" in info.filename or Path(info.filename).is_absolute():
                raise SystemExit(f"unsafe zip entry path: {info.filename!r}")
            mode_bits = (info.external_attr >> 16) & 0xFFFF
            if stat.S_ISLNK(mode_bits):
                raise SystemExit(f"refusing symlink in toolchain zip: {info.filename!r}")
            target = _assert_within_dir(dest_resolved, dest_resolved / info.filename, info.filename)
            if info.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src_fp, target.open("wb") as dst_fp:
                shutil.copyfileobj(src_fp, dst_fp)


def mark_bin_executables(bin_dir: Path) -> None:
    """Ensure all non-Wasm binaries under bin/ (including bin/internal/tcc) are +x on POSIX."""
    if os.name != "posix" or not bin_dir.is_dir():
        return
    for child in bin_dir.rglob("*"):
        if child.is_file() and not child.is_symlink() and child.suffix != ".wasm":
            child.chmod(child.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def install_pinned(moon_home: Path, *, force: bool = False) -> None:
    allow_overwrite = force or os.environ.get("GITHUB_ACTIONS", "").lower() == "true"
    if moon_home.exists() and any(moon_home.iterdir()) and not allow_overwrite:
        raise SystemExit(
            f"refusing to overwrite existing non-empty directory {moon_home}; "
            "pass --force to replace it"
        )

    target, ext = detect_moonbit_target()
    encoded_ver = urllib.parse.quote(PINNED_MOONBIT_VERSION, safe="")
    bin_url = f"https://cli.moonbitlang.com/binaries/{encoded_ver}/moonbit-{target}.{ext}"
    core_url = f"https://cli.moonbitlang.com/cores/core-{encoded_ver}.tar.gz"

    expected_bin_sha = PINNED_MOONBIT_ARCHIVE_SHA256[target]
    expected_core_sha = PINNED_MOONBIT_ARCHIVE_SHA256["core"]

    with tempfile.TemporaryDirectory(prefix="cuesmith_moon_install_") as td:
        tmp = Path(td)
        bin_arc = tmp / f"moonbit-{target}.{ext}"
        core_arc = tmp / "core.tar.gz"
        print(f"Downloading pinned MoonBit {PINNED_MOONBIT_VERSION} ({target})...")
        download_and_verify(bin_url, bin_arc, expected_bin_sha)
        print(f"Verified SHA-256 ({expected_bin_sha}) for {bin_arc.name}")

        print(f"Downloading pinned MoonBit core {PINNED_MOONBIT_VERSION}...")
        download_and_verify(core_url, core_arc, expected_core_sha)
        print(f"Verified SHA-256 ({expected_core_sha}) for {core_arc.name}")

        stage_dir = tmp / "moon_home_stage"
        stage_dir.mkdir(parents=True, exist_ok=True)
        if ext == "zip":
            safe_extract_zip(bin_arc, stage_dir)
        else:
            safe_extract_tar(bin_arc, stage_dir, allow_internal_symlinks=False)

        lib_dir = stage_dir / "lib"
        lib_dir.mkdir(parents=True, exist_ok=True)
        safe_extract_tar(core_arc, lib_dir, allow_internal_symlinks=True)

        # Verify core/NOTICE before touching destination moon_home.
        core_notice = stage_dir / "lib" / "core" / "NOTICE"
        if not core_notice.is_file():
            raise SystemExit(f"missing core NOTICE after extraction: {core_notice}")
        actual_core_notice_sha = hashlib.sha256(
            core_notice.read_bytes().replace(b"\r\n", b"\n")
        ).hexdigest()
        expected_core_notice_sha = REQUIRED_LICENSE_SHA256["LICENSES/MoonBit-Core-NOTICE.txt"]
        if actual_core_notice_sha != expected_core_notice_sha:
            raise SystemExit(
                f"installed core/NOTICE SHA-256 {actual_core_notice_sha} != "
                f"expected {expected_core_notice_sha}"
            )

        mark_bin_executables(stage_dir / "bin")

        if moon_home.exists():
            shutil.rmtree(moon_home)
        moon_home.parent.mkdir(parents=True, exist_ok=True)
        shutil.move(str(stage_dir), str(moon_home))

    moon_exe = moon_home / "bin" / ("moon.exe" if os.name == "nt" else "moon")
    env = {**os.environ, "PATH": f"{moon_home / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}"}

    # Bundle core for all standard targets just like upstream installer.
    for target_args in (
        ["bundle", "--all"],
        ["bundle", "--warn-list", "-a", "--target", "wasm-gc", "--quiet"],
    ):
        proc = subprocess.run(
            [str(moon_exe), "-C", str(moon_home / "lib" / "core"), *target_args],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        if proc.returncode != 0:
            raise SystemExit(
                f"moon {' '.join(target_args)} failed ({proc.returncode}):\n"
                f"{proc.stdout}\n{proc.stderr}"
            )

    ver_proc = subprocess.run(
        [str(moon_exe), "version", "--all"],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=True,
    )
    print(ver_proc.stdout.strip())
    if PINNED_MOONBIT_VERSION not in ver_proc.stdout:
        raise SystemExit(
            f"installed moon version output does not contain pinned {PINNED_MOONBIT_VERSION!r}"
        )

    github_path = os.environ.get("GITHUB_PATH")
    if github_path:
        with open(github_path, "a", encoding="utf-8") as fp:
            fp.write(f"{moon_home / 'bin'}\n")


def run_self_tests() -> None:
    with tempfile.TemporaryDirectory(prefix="cuesmith_moon_install_st_") as td:
        tmp = Path(td)

        # 1. Internal relative symlink allowed for core archives (README.md -> README.mbt.md)
        core_tar = tmp / "core_ok.tar.gz"
        with tarfile.open(core_tar, "w:gz") as tf:
            body = b"# Async FS\n"
            ti = tarfile.TarInfo("core/async/fs/README.mbt.md")
            ti.size = len(body)
            tf.addfile(ti, io.BytesIO(body))
            sym = tarfile.TarInfo("core/async/fs/README.md")
            sym.type = tarfile.SYMTYPE
            sym.linkname = "README.mbt.md"
            tf.addfile(sym)
        dst_ok = tmp / "out_ok"
        dst_ok.mkdir()
        safe_extract_tar(core_tar, dst_ok, allow_internal_symlinks=True)
        readme = dst_ok / "core" / "async" / "fs" / "README.md"
        if readme.read_bytes() != body:
            raise AssertionError("internal relative symlink failed to resolve/materialize")

        # 2. Same symlink rejected when allow_internal_symlinks=False (toolchain tar)
        dst_no_sym = tmp / "out_nosym"
        dst_no_sym.mkdir()
        try:
            safe_extract_tar(core_tar, dst_no_sym, allow_internal_symlinks=False)
            raise AssertionError("expected symlink refusal when allow_internal_symlinks=False")
        except SystemExit:
            pass

        # 3. Escaping symlink rejected even when allow_internal_symlinks=True
        bad_sym_tar = tmp / "bad_sym.tar.gz"
        with tarfile.open(bad_sym_tar, "w:gz") as tf:
            sym = tarfile.TarInfo("core/escape.txt")
            sym.type = tarfile.SYMTYPE
            sym.linkname = "../../outside.txt"
            tf.addfile(sym)
        dst_bad = tmp / "out_bad"
        dst_bad.mkdir()
        try:
            safe_extract_tar(bad_sym_tar, dst_bad, allow_internal_symlinks=True)
            raise AssertionError("expected escaping symlink to be rejected")
        except SystemExit:
            pass

        # 4. Sibling-prefix traversal rejected (../out_ok2 vs out_ok)
        pref_tar = tmp / "pref.tar.gz"
        with tarfile.open(pref_tar, "w:gz") as tf:
            ti = tarfile.TarInfo("../out_ok2/evil.txt")
            ti.size = 3
            tf.addfile(ti, io.BytesIO(b"bad"))
        try:
            safe_extract_tar(pref_tar, dst_ok, allow_internal_symlinks=True)
            raise AssertionError("expected sibling-prefix traversal to be rejected")
        except SystemExit:
            pass

        # 5. Non-empty moon_home refused without --force (outside GITHUB_ACTIONS)
        existing = tmp / "existing_moon"
        existing.mkdir()
        (existing / "sentinel").write_text("keep", encoding="utf-8")
        old_gha = os.environ.pop("GITHUB_ACTIONS", None)
        try:
            try:
                install_pinned(existing, force=False)
                raise AssertionError("expected non-empty moon_home to be refused without --force")
            except SystemExit:
                pass
        finally:
            if old_gha is not None:
                os.environ["GITHUB_ACTIONS"] = old_gha
        if not (existing / "sentinel").is_file():
            raise AssertionError("refused install deleted existing moon_home")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Install SHA-256-verified pinned MoonBit toolchain."
    )
    parser.add_argument(
        "--moon-home",
        type=Path,
        default=Path.home() / ".moon",
        help="Target installation directory (default: ~/.moon).",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Allow replacing an existing non-empty --moon-home directory.",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run offline archive-extraction and overwrite-guard self-tests.",
    )
    args = parser.parse_args(argv)
    if args.self_test:
        run_self_tests()
        print("PASS: install_moonbit_pinned.py self-tests passed.")
        return 0
    install_pinned(args.moon_home, force=args.force)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
