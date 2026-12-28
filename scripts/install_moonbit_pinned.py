#!/usr/bin/env python3
"""Install the pinned MoonBit toolchain with cryptographic SHA-256 verification.

Used by GitHub Actions CI, release, and Pages workflows so every distributed
native CLI binary and Web IDE JS bundle is compiled by the exact same verified
toolchain version and `moonbitlang/core` archive recorded in `legal_manifest.py`.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import os
import platform as py_platform
import re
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
    validate_pinned_moonc_version,
)

PINNED_MOON_CLI_VERSION = "0.1.20261218"


def _normalize_reported_tool_path(
    raw_path: str,
    *,
    is_windows: bool,
    home_dir: Path | None = None,
) -> str:
    cleaned = raw_path.strip()
    if cleaned.startswith("~/") or cleaned.startswith("~\\"):
        base_home = home_dir if home_dir is not None else Path.home()
        rel_tail = cleaned[2:].replace("\\", "/")
        expanded = str(base_home / rel_tail)
    else:
        expanded = cleaned
    if is_windows == (os.name == "nt"):
        p = Path(expanded)
        if p.exists():
            expanded = str(p.resolve())
    if is_windows:
        return os.path.normcase(os.path.normpath(expanded.replace("/", "\\")))
    return os.path.normpath(expanded)


def validate_installed_toolchain_versions(
    lines: list[str],
    moon_home: Path,
    *,
    is_windows: bool | None = None,
    home_dir: Path | None = None,
) -> None:
    """Verify moon, moonc, and moonrun versions AND resolved executable paths."""
    win = (os.name == "nt") if is_windows is None else is_windows
    suffix = ".exe" if win else ""

    validate_pinned_moonc_version(lines, label="installed MoonBit")

    expected_specs = (
        (
            "moon",
            rf"^moon\s+{re.escape(PINNED_MOON_CLI_VERSION)}\s+\([^)]+\)\s+(.+)$",
        ),
        (
            "moonc",
            rf"^moonc\s+v?{re.escape(PINNED_MOONBIT_VERSION)}\s+\([^)]+\)\s+(.+)$",
        ),
        (
            "moonrun",
            rf"^moonrun\s+{re.escape(PINNED_MOON_CLI_VERSION)}\s+\([^)]+\)\s+(.+)$",
        ),
    )

    non_empty = [ln.strip() for ln in lines if ln.strip()]
    for tool_name, pattern in expected_specs:
        matching_lines = [
            ln for ln in non_empty if re.match(rf"^{re.escape(tool_name)}(?:\s|$)", ln)
        ]
        if len(matching_lines) != 1:
            raise SystemExit(
                f"installed MoonBit: expected exactly 1 `{tool_name}` line in `moon version --all`, "
                f"got {matching_lines!r}"
            )
        m = re.fullmatch(pattern, matching_lines[0])
        if m is None:
            raise SystemExit(
                f"installed MoonBit: unexpected `{tool_name}` version line: {matching_lines[0]!r}"
            )
        reported_norm = _normalize_reported_tool_path(
            m.group(1), is_windows=win, home_dir=home_dir
        )
        expected_norm = _normalize_reported_tool_path(
            str(moon_home / "bin" / f"{tool_name}{suffix}"),
            is_windows=win,
            home_dir=home_dir,
        )
        if reported_norm != expected_norm:
            raise SystemExit(
                f"installed MoonBit: `{tool_name}` resolved to unexpected path "
                f"{m.group(1)!r} (expected {expected_norm!r})"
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


def _archive_path(root: Path, name: str) -> Path:
    if not name or "\x00" in name or "\\" in name or ":" in name:
        raise SystemExit(f"unsafe archive member: {name!r}")

    while name.startswith("./"):
        name = name[2:]

    if name in ("", "."):
        return root

    parts = name.rstrip("/").split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise SystemExit(f"unsafe archive member: {name!r}")

    target = root.joinpath(*parts)
    if not target.resolve().is_relative_to(root):
        raise SystemExit(f"archive member escapes destination: {name!r}")
    return target


def safe_extract_tar(
    archive: Path,
    dest_dir: Path,
    *,
    core: bool = False,
) -> None:
    root = dest_dir.resolve()
    aliases: list[tuple[Path, Path]] = []
    seen: set[Path] = set()

    with tarfile.open(archive, "r:gz") as tf:
        for member in tf:
            dst = _archive_path(root, member.name)

            if dst == root:
                if not member.isdir():
                    raise SystemExit(f"invalid root member: {member.name!r}")
                continue

            if dst in seen:
                raise SystemExit(f"duplicate tar member: {member.name!r}")
            seen.add(dst)

            if core and not dst.is_relative_to(root / "core"):
                raise SystemExit(f"unexpected core member: {member.name!r}")

            if member.issym():
                if (
                    not core
                    or dst.name != "README.md"
                    or member.linkname != "README.mbt.md"
                ):
                    raise SystemExit(
                        f"unexpected symlink: {member.name!r} -> {member.linkname!r}"
                    )
                aliases.append((dst, dst.with_name("README.mbt.md")))
                continue

            if member.isdir():
                dst.mkdir(parents=True, exist_ok=True)
                continue

            if not member.isreg():
                raise SystemExit(f"unexpected tar member type: {member.name!r}")

            dst.parent.mkdir(parents=True, exist_ok=True)
            source = tf.extractfile(member)
            if source is None:
                raise SystemExit(f"unreadable tar member: {member.name!r}")

            with source, dst.open("xb") as output:
                shutil.copyfileobj(source, output)

    for dst, source in aliases:
        if source not in seen or source.is_symlink() or not source.is_file():
            raise SystemExit(f"missing core README target: {source}")
        with source.open("rb") as src, dst.open("xb") as output:
            shutil.copyfileobj(src, output)


def safe_extract_zip(archive: Path, dest_dir: Path) -> None:
    root = dest_dir.resolve()
    seen: set[Path] = set()

    with zipfile.ZipFile(archive, "r") as zf:
        for info in zf.infolist():
            if info.orig_filename != info.filename:
                raise SystemExit(f"invalid ZIP filename: {info.orig_filename!r}")

            dst = _archive_path(root, info.filename)
            if dst == root or dst in seen:
                raise SystemExit(f"invalid or duplicate ZIP member: {info.filename!r}")
            seen.add(dst)

            kind = stat.S_IFMT(info.external_attr >> 16)
            expected_kind = stat.S_IFDIR if info.is_dir() else stat.S_IFREG
            if kind not in (0, expected_kind):
                raise SystemExit(f"unexpected ZIP member type: {info.filename!r}")

            if info.is_dir():
                dst.mkdir(parents=True, exist_ok=True)
                continue

            dst.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as source, dst.open("xb") as output:
                shutil.copyfileobj(source, output)


def install_pinned(moon_home: Path) -> None:
    moon_home = Path(os.path.abspath(moon_home))
    if os.path.lexists(moon_home):
        raise SystemExit(
            f"refusing to replace an existing MoonBit directory: {moon_home}"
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

        moon_home.mkdir(mode=0o700, parents=True, exist_ok=False)
        if ext == "zip":
            safe_extract_zip(bin_arc, moon_home)
        else:
            safe_extract_tar(bin_arc, moon_home)

        lib_dir = moon_home / "lib"
        lib_dir.mkdir(parents=True, exist_ok=True)
        safe_extract_tar(core_arc, lib_dir, core=True)

        bin_dir = moon_home / "bin"
        if not bin_dir.is_dir():
            raise SystemExit(f"missing toolchain bin directory: {bin_dir}")

        if os.name == "posix":
            for child in sorted(bin_dir.iterdir()):
                if child.is_file() and child.suffix != ".wasm":
                    child.chmod(0o755)

            tcc = bin_dir / "internal" / "tcc"
            if not tcc.is_file() or tcc.is_symlink():
                raise SystemExit(f"missing internal tcc executable: {tcc}")
            tcc.chmod(0o755)

        suffix = ".exe" if os.name == "nt" else ""
        for tool in ("moon", "moonc", "moonrun"):
            exe = bin_dir / f"{tool}{suffix}"
            if not exe.is_file() or exe.is_symlink():
                raise SystemExit(f"missing toolchain executable: {exe}")
            if os.name == "posix" and not os.access(exe, os.X_OK):
                raise SystemExit(f"toolchain executable lacks +x: {exe}")

    # Verify core/NOTICE matches repository LICENSES/MoonBit-Core-NOTICE.txt.
    core_notice = moon_home / "lib" / "core" / "NOTICE"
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

    moon_exe = moon_home / "bin" / ("moon.exe" if os.name == "nt" else "moon")
    env = {
        **os.environ,
        "MOON_HOME": str(moon_home),
        "PATH": f"{moon_home / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}",
    }

    # Bundle core for all standard targets just like upstream installer.
    for target_args in (
        ["bundle", "--warn-list", "-a", "--all"],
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
    validate_installed_toolchain_versions(
        ver_proc.stdout.splitlines(),
        moon_home,
    )

    suffix = ".exe" if os.name == "nt" else ""
    for tool in ("moon", "moonc", "moonrun"):
        expected_exe = (moon_home / "bin" / f"{tool}{suffix}").resolve()
        found_on_path = shutil.which(tool, path=env["PATH"])
        if not found_on_path or Path(found_on_path).resolve() != expected_exe:
            raise SystemExit(
                f"installed MoonBit: PATH lookup for `{tool}` resolved to "
                f"{found_on_path!r}, expected {str(expected_exe)!r}"
            )

    github_path = os.environ.get("GITHUB_PATH")
    github_env = os.environ.get("GITHUB_ENV")

    if github_path:
        with open(github_path, "a", encoding="utf-8") as fp:
            fp.write(f"{moon_home / 'bin'}\n")

    if github_env:
        with open(github_env, "a", encoding="utf-8") as fp:
            fp.write(f"MOON_HOME={moon_home}\n")

    print(f"MOON_HOME={moon_home}")


def run_self_tests() -> None:
    with tempfile.TemporaryDirectory(prefix="cuesmith_moon_install_st_") as td:
        tmp = Path(td)

        # 1. Core README.md -> README.mbt.md symlink materialized as regular file
        core_tar = tmp / "core_ok.tar.gz"
        with tarfile.open(core_tar, "w:gz") as tf:
            body = b"# Async FS\n"
            ti = tarfile.TarInfo("./core/async/fs/README.mbt.md")
            ti.size = len(body)
            tf.addfile(ti, io.BytesIO(body))
            sym = tarfile.TarInfo("./core/async/fs/README.md")
            sym.type = tarfile.SYMTYPE
            sym.linkname = "README.mbt.md"
            tf.addfile(sym)
        dst_ok = tmp / "out_ok"
        dst_ok.mkdir()
        safe_extract_tar(core_tar, dst_ok, core=True)
        readme = dst_ok / "core" / "async" / "fs" / "README.md"
        if readme.is_symlink() or readme.read_bytes() != body:
            raise AssertionError("core README alias was not materialized as a regular file")

        # 2. Toolchain tar (core=False) rejects any symlink
        dst_no_sym = tmp / "out_nosym"
        dst_no_sym.mkdir()
        try:
            safe_extract_tar(core_tar, dst_no_sym, core=False)
            raise AssertionError("expected symlink refusal when core=False")
        except SystemExit:
            pass

        # 3. Core tar rejects non-README symlinks or escaping targets
        bad_sym_tar = tmp / "bad_sym.tar.gz"
        with tarfile.open(bad_sym_tar, "w:gz") as tf:
            sym = tarfile.TarInfo("core/escape.txt")
            sym.type = tarfile.SYMTYPE
            sym.linkname = "../../outside.txt"
            tf.addfile(sym)
        dst_bad = tmp / "out_bad"
        dst_bad.mkdir()
        try:
            safe_extract_tar(bad_sym_tar, dst_bad, core=True)
            raise AssertionError("expected unexpected symlink to be rejected")
        except SystemExit:
            pass

        # 4. Sibling-prefix traversal rejected (../out_ok2 vs out_ok)
        pref_tar = tmp / "pref.tar.gz"
        with tarfile.open(pref_tar, "w:gz") as tf:
            ti = tarfile.TarInfo("../out_ok2/evil.txt")
            ti.size = 3
            tf.addfile(ti, io.BytesIO(b"bad"))
        try:
            safe_extract_tar(pref_tar, dst_ok, core=True)
            raise AssertionError("expected sibling-prefix traversal to be rejected")
        except SystemExit:
            pass

        # 5. Existing moon_home always refused
        existing = tmp / "existing_moon"
        existing.mkdir()
        (existing / "sentinel").write_text("keep", encoding="utf-8")
        try:
            install_pinned(existing)
            raise AssertionError("expected existing moon_home to be refused")
        except SystemExit:
            pass
        if not (existing / "sentinel").is_file():
            raise AssertionError("refused install deleted existing moon_home")

        # 6. Toolchain version & executable-path verification across all 4 observed v0.3.2 runner layouts
        runner_fixtures = (
            (
                "linux-x86_64",
                Path("/home/runner"),
                Path("/home/runner/work/_temp/cuesmith-pinned-moon"),
                False,
                [
                    f"moon {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) ~/work/_temp/cuesmith-pinned-moon/bin/moon",
                    f"moonc v{PINNED_MOONBIT_VERSION} (2026-12-22) ~/work/_temp/cuesmith-pinned-moon/bin/moonc",
                    f"moonrun {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) ~/work/_temp/cuesmith-pinned-moon/bin/moonrun",
                ],
            ),
            (
                "linux-arm64",
                Path("/home/runner"),
                Path("/home/runner/work/_temp/cuesmith-pinned-moon"),
                False,
                [
                    f"moon {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) ~/work/_temp/cuesmith-pinned-moon/bin/moon",
                    f"moonc v{PINNED_MOONBIT_VERSION} (2026-12-22) ~/work/_temp/cuesmith-pinned-moon/bin/moonc",
                    f"moonrun {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) ~/work/_temp/cuesmith-pinned-moon/bin/moonrun",
                ],
            ),
            (
                "macos-arm64",
                Path("/Users/runner"),
                Path("/Users/runner/work/_temp/cuesmith-pinned-moon"),
                False,
                [
                    f"moon {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) ~/work/_temp/cuesmith-pinned-moon/bin/moon",
                    f"moonc v{PINNED_MOONBIT_VERSION} (2026-12-22) ~/work/_temp/cuesmith-pinned-moon/bin/moonc",
                    f"moonrun {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) ~/work/_temp/cuesmith-pinned-moon/bin/moonrun",
                ],
            ),
            (
                "windows-x86_64",
                None,
                Path(r"D:\a\_temp\cuesmith-pinned-moon"),
                True,
                [
                    f"moon {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) D:\\a\\_temp\\cuesmith-pinned-moon\\bin\\moon.exe",
                    f"moonc v{PINNED_MOONBIT_VERSION} (2026-12-22) D:\\a\\_temp\\cuesmith-pinned-moon\\bin\\moonc.exe",
                    f"moonrun {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) D:\\a\\_temp\\cuesmith-pinned-moon\\bin\\moonrun.exe",
                ],
            ),
        )
        for _plat_lbl, f_home, f_mhome, f_win, f_lines in runner_fixtures:
            validate_installed_toolchain_versions(
                f_lines,
                f_mhome,
                is_windows=f_win,
                home_dir=f_home,
            )

        fake_home = Path("/home/runner")
        posix_moon_home = Path("/home/runner/work/_temp/cuesmith-pinned-moon")
        valid_posix_lines = runner_fixtures[0][4]

        for bad_label, bad_lines in (
            (
                "wrong moon version",
                [valid_posix_lines[0].replace(PINNED_MOON_CLI_VERSION, "0.1.20250101"), *valid_posix_lines[1:]],
            ),
            (
                "wrong moonrun version",
                [*valid_posix_lines[:2], valid_posix_lines[2].replace(PINNED_MOON_CLI_VERSION, "0.1.20250101")],
            ),
            (
                "missing moonrun line",
                valid_posix_lines[:2],
            ),
            (
                "wrong moon path",
                [f"moon {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) /usr/local/bin/moon", *valid_posix_lines[1:]],
            ),
            (
                "wrong moonrun path",
                [*valid_posix_lines[:2], f"moonrun {PINNED_MOON_CLI_VERSION} (6ec65ea 2026-12-18) /usr/local/bin/moonrun"],
            ),
        ):
            try:
                validate_installed_toolchain_versions(
                    bad_lines,
                    posix_moon_home,
                    is_windows=False,
                    home_dir=fake_home,
                )
                raise AssertionError(f"expected toolchain check failure for {bad_label}")
            except SystemExit:
                pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Install SHA-256-verified pinned MoonBit toolchain."
    )
    parser.add_argument(
        "--moon-home",
        type=Path,
        default=None,
        help="New, non-existing installation directory.",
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

    moon_home = args.moon_home
    if moon_home is None:
        runner_temp = os.environ.get("RUNNER_TEMP")
        if not runner_temp:
            parser.error("--moon-home is required outside GitHub Actions")
        moon_home = Path(runner_temp) / "cuesmith-pinned-moon"

    install_pinned(moon_home)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
