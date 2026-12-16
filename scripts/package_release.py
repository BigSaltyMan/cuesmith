#!/usr/bin/env python3
"""Deterministic cross-platform release packager and verifier for CueSmith."""

from __future__ import annotations

import argparse
import datetime
import gzip
import hashlib
import io
import json
import os
import platform as py_platform
import re
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from pathlib import Path
from typing import Any

SUPPORTED_PLATFORMS: tuple[str, ...] = (
    "windows-x86_64",
    "linux-x86_64",
    "linux-arm64",
    "macos-arm64",
)

# Fixed UTC timestamp for reproducible archives (2026-12-01T00:00:00Z).
FIXED_ARCHIVE_EPOCH = 1796083200
FIXED_ZIP_DATE_TIME = (2026, 12, 1, 0, 0, 0)

REQUIRED_BUILD_INFO_KEYS: tuple[str, ...] = (
    "version",
    "commit",
    "platform",
    "archive",
    "sha256",
    "bytes",
    "binary_sha256",
    "binary_format",
    "toolchain",
    "link_inputs",
    "built_at_utc",
)

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from build_cli import (  # noqa: E402
    _parse_pe_imports,
    git_build_identity,
    inspect_native_binary_header,
    is_allowed_linux_dynamic_import,
    is_allowed_macos_dynamic_import,
    is_windows_dynamic_crt_import,
)
from legal_manifest import (  # noqa: E402
    APACHE_LICENSE_SHA256,
    LEGAL_BUNDLE_ASSETS,
    PINNED_MOONBIT_VERSION,
    REQUIRED_LICENSE_FILES,
    REQUIRED_LICENSE_SHA256,
    REQUIRED_NOTICE_MARKERS,
    load_validated_license_bytes,
    validate_release_provenance,
    verify_notice_bytes,
)
from release_audit import (  # noqa: E402
    safe_extract_tar,
    safe_extract_zip,
)

EDITOR_LSP_FILES: tuple[str, ...] = (
    "examples/editor-lsp/README.md",
    "examples/editor-lsp/vscode/settings.json",
    "examples/editor-lsp/neovim/cuesmith_lsp.lua",
)

COMMON_ARCHIVE_DOCS: tuple[str, ...] = (
    *LEGAL_BUNDLE_ASSETS,
    "README.md",
    "CHANGELOG.md",
    *EDITOR_LSP_FILES,
)

SHA256_LINE_RE = re.compile(r"^([0-9a-f]{64})  ([^\s/\\][^/\\]*)$")
SEMVER_RE = re.compile(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$")
CLI_ARCHIVE_RE = re.compile(
    r"^cuesmith-v(?P<version>[0-9A-Za-z.+-]+)-(?P<platform>windows-x86_64|linux-x86_64|linux-arm64|macos-arm64)\.(?P<ext>zip|tar\.gz)$"
)
WEB_IDE_ARCHIVE_RE = re.compile(
    r"^cuesmith-v(?P<version>[0-9A-Za-z.+-]+)-web-ide\.tar\.gz$"
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _is_junction(path: Path) -> bool:
    isjunction = getattr(os.path, "isjunction", None)
    return bool(isjunction(path)) if isjunction is not None else False


def validate_dir_path(path: Path, *, must_exist: bool = False) -> Path:
    probe = path
    while not probe.exists() and not probe.is_symlink() and not _is_junction(probe):
        next_probe = probe.parent
        if next_probe == probe:
            break
        probe = next_probe
    if probe.is_symlink() or _is_junction(probe):
        raise SystemExit(f"refusing to use symlink/junction directory: {probe}")
    if path.is_symlink() or _is_junction(path):
        raise SystemExit(f"refusing to use symlink/junction directory: {path}")
    if path.exists() and not path.is_dir():
        raise SystemExit(f"expected a directory path, not a file: {path}")
    if must_exist and not path.is_dir():
        raise SystemExit(f"directory does not exist: {path}")
    return path


def validate_regular_file(path: Path, *, label: str = "file") -> Path:
    probe = path.parent
    while probe != probe.parent:
        if probe.is_symlink() or _is_junction(probe):
            raise SystemExit(f"refusing to follow symlink/junction parent for {label}: {probe}")
        if not probe.exists():
            probe = probe.parent
            continue
        break
    if path.is_symlink() or _is_junction(path):
        raise SystemExit(f"refusing to use symlink/junction for {label}: {path}")
    if not path.exists() or not path.is_file():
        raise SystemExit(f"{label} does not exist or is not a regular file: {path}")
    return path


def validate_output_file_target(dst: Path) -> None:
    validate_dir_path(dst.parent, must_exist=False)
    if dst.is_symlink() or _is_junction(dst):
        raise SystemExit(f"refusing to overwrite symlink/junction target: {dst}")
    if dst.exists() and dst.is_dir():
        raise SystemExit(f"refusing to overwrite directory target: {dst}")


def atomic_write_bytes(dst: Path, data: bytes) -> None:
    validate_output_file_target(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    validate_dir_path(dst.parent, must_exist=True)
    validate_output_file_target(dst)

    fd, tmp_name = tempfile.mkstemp(
        dir=str(dst.parent), prefix=f".{dst.name}.", suffix=".tmp"
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as fp:
            fp.write(data)
            fp.flush()
            os.fsync(fp.fileno())
        validate_output_file_target(dst)
        os.replace(tmp_path, dst)
    finally:
        if tmp_path.exists():
            try:
                tmp_path.unlink()
            except OSError:
                pass


def atomic_write_text(dst: Path, text: str) -> None:
    atomic_write_bytes(dst, text.encode("utf-8"))


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> tuple[str, int]:
    validate_regular_file(path, label=str(path))
    h = hashlib.sha256()
    total = 0
    with path.open("rb") as fp:
        while True:
            chunk = fp.read(65536)
            if not chunk:
                break
            h.update(chunk)
            total += len(chunk)
    return h.hexdigest(), total


def detect_host_platform() -> str:
    sys_name = py_platform.system().lower()
    machine = py_platform.machine().lower()

    if sys_name == "windows" and machine in ("amd64", "x86_64", "x64"):
        return "windows-x86_64"
    if sys_name == "linux" and machine in ("x86_64", "amd64"):
        return "linux-x86_64"
    if sys_name == "linux" and machine in ("aarch64", "arm64"):
        return "linux-arm64"
    if sys_name == "darwin" and machine in ("arm64", "aarch64"):
        return "macos-arm64"
    raise SystemExit(
        f"unsupported host platform ({sys_name}/{machine}); "
        f"expected one of {', '.join(SUPPORTED_PLATFORMS)}"
    )


def validate_platform(plat: str | None) -> str:
    if plat is None:
        return detect_host_platform()
    if plat not in SUPPORTED_PLATFORMS:
        raise SystemExit(
            f"unsupported --platform {plat!r}; "
            f"expected one of {', '.join(SUPPORTED_PLATFORMS)}"
        )
    return plat


def binary_name_for_platform(plat: str) -> str:
    return "cuesmith.exe" if plat.startswith("windows-") else "cuesmith"


def archive_name_for(version: str, plat: str) -> str:
    ext = "zip" if plat.startswith("windows-") else "tar.gz"
    return f"cuesmith-v{version}-{plat}.{ext}"


def read_moon_mod_version(root: Path) -> str:
    moon_mod = root / "moon.mod"
    validate_regular_file(moon_mod, label="moon.mod")
    text = moon_mod.read_text(encoding="utf-8")
    for line in text.splitlines():
        m = re.match(r'^\s*version\s*=\s*"([^"]*)"\s*$', line)
        if m:
            ver = m.group(1).strip()
            if not SEMVER_RE.match(ver):
                raise SystemExit(f"invalid SemVer version in moon.mod: {ver!r}")
            return ver
    raise SystemExit(f"missing 'version' field in {moon_mod}")


def detect_git_commit(root: Path) -> str:
    proc = subprocess.run(
        ["git", "rev-parse", "HEAD"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise SystemExit(f"failed to read git commit from {root}: {proc.stderr.strip()}")
    commit = proc.stdout.strip()
    if not commit:
        raise SystemExit(f"empty git commit from {root}")
    return commit


def detect_toolchain_version(root: Path) -> str:
    proc = subprocess.run(
        ["moon", "version"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        return proc.stdout.strip().splitlines()[0].strip()
    return "unknown"


def utc_now_iso() -> str:
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _build_native_via_build_cli(plat: str) -> Path:
    host_plat = detect_host_platform()
    if plat != host_plat:
        raise SystemExit(
            f"cannot build native binary for --platform {plat!r} on host {host_plat!r}; "
            "pass --binary <path> explicitly"
        )
    scripts_dir = str(Path(__file__).resolve().parent)
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)
    import build_cli  # noqa: E402

    return build_cli.build_cli()


def _collect_archive_payload(
    root: Path, version: str, plat: str, binary_path: Path
) -> tuple[str, list[tuple[str, bytes | None, int]], str, str]:
    """Return (root_dir_name, sorted entries, binary_sha256, binary_format)."""
    validate_regular_file(binary_path, label="CLI binary")
    bin_bytes = binary_path.read_bytes()
    bin_format = inspect_native_binary_header(bin_bytes, plat)
    bin_sha256 = sha256_bytes(bin_bytes)
    top_dir = f"cuesmith-v{version}-{plat}"
    bin_rel = binary_name_for_platform(plat)

    file_entries: dict[str, tuple[bytes, int]] = {}
    file_entries[f"{top_dir}/{bin_rel}"] = (bin_bytes, 0o755)

    for rel in COMMON_ARCHIVE_DOCS:
        src = root / rel
        validate_regular_file(src, label=rel)
        file_entries[f"{top_dir}/{rel}"] = (src.read_bytes(), 0o644)

    dir_set: set[str] = {f"{top_dir}/"}
    for arcpath in file_entries:
        parts = arcpath.split("/")[:-1]
        for idx in range(1, len(parts) + 1):
            dir_set.add("/".join(parts[:idx]) + "/")

    entries: list[tuple[str, bytes | None, int]] = []
    for d in sorted(dir_set):
        entries.append((d, None, 0o755))
    for f in sorted(file_entries):
        data, mode = file_entries[f]
        entries.append((f, data, mode))
    return top_dir, entries, bin_sha256, bin_format


def build_deterministic_zip_bytes(
    entries: list[tuple[str, bytes | None, int]],
    *,
    date_time: tuple[int, int, int, int, int, int] = FIXED_ZIP_DATE_TIME,
) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(
        buf, mode="w", compression=zipfile.ZIP_DEFLATED, compresslevel=9
    ) as zf:
        for arcname, data, mode in entries:
            zi = zipfile.ZipInfo(filename=arcname, date_time=date_time)
            zi.create_system = 3  # Unix permissions
            if data is None:
                zi.compress_type = zipfile.ZIP_STORED
                zi.external_attr = ((stat.S_IFDIR | mode) << 16) | 0x10
                zf.writestr(zi, b"")
            else:
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = (stat.S_IFREG | mode) << 16
                zf.writestr(zi, data)
    return buf.getvalue()


def build_deterministic_targz_bytes(
    entries: list[tuple[str, bytes | None, int]],
    *,
    epoch: int = FIXED_ARCHIVE_EPOCH,
) -> bytes:
    buf = io.BytesIO()
    with gzip.GzipFile(
        filename="", mode="wb", compresslevel=9, fileobj=buf, mtime=0
    ) as gz_fp:
        with tarfile.open(
            fileobj=gz_fp, mode="w", format=tarfile.USTAR_FORMAT
        ) as tf:
            for arcname, data, mode in entries:
                clean_name = arcname.rstrip("/")
                info = tarfile.TarInfo(name=clean_name)
                info.mtime = epoch
                info.uid = 0
                info.gid = 0
                info.uname = ""
                info.gname = ""
                if data is None:
                    info.type = tarfile.DIRTYPE
                    info.mode = mode
                    info.size = 0
                    tf.addfile(info)
                else:
                    info.type = tarfile.REGTYPE
                    info.mode = mode
                    info.size = len(data)
                    tf.addfile(info, io.BytesIO(data))
    return buf.getvalue()


def format_sha256sums(entries: list[tuple[str, str]]) -> str:
    sorted_entries = sorted(entries, key=lambda item: item[1])
    return "".join(f"{digest}  {name}\n" for digest, name in sorted_entries)


def parse_sha256sums(path: Path) -> list[tuple[str, str]]:
    validate_regular_file(path, label=path.name)
    raw = path.read_bytes()
    if b"\r" in raw:
        raise SystemExit(f"{path} contains CR characters; expected LF-only lines")
    text = raw.decode("utf-8")
    if not text.strip():
        raise SystemExit(f"{path} is empty")
    parsed: list[tuple[str, str]] = []
    seen_names: set[str] = set()
    for idx, line in enumerate(text.splitlines(), start=1):
        if not line:
            raise SystemExit(f"{path}:{idx}: empty line not allowed")
        m = SHA256_LINE_RE.match(line)
        if not m:
            raise SystemExit(
                f"{path}:{idx}: invalid SHA256SUMS line format: {line!r}"
            )
        digest, name = m.group(1), m.group(2)
        if name in (".", "..") or "/" in name or "\\" in name or "\x00" in name:
            raise SystemExit(f"{path}:{idx}: unsafe filename in checksums: {name!r}")
        if name in seen_names:
            raise SystemExit(f"{path}:{idx}: duplicate filename {name!r}")
        seen_names.add(name)
        parsed.append((digest, name))
    return parsed


def _validate_archive_entry_path(raw_name: str, *, is_dir: bool) -> str:
    if "\x00" in raw_name:
        raise SystemExit(f"archive entry contains NUL byte: {raw_name!r}")
    if "\\" in raw_name:
        raise SystemExit(f"archive entry contains backslash: {raw_name!r}")
    if raw_name.startswith("/"):
        raise SystemExit(f"archive entry must not be absolute: {raw_name!r}")
    if len(raw_name) >= 2 and raw_name[0].isascii() and raw_name[0].isalpha() and raw_name[1] == ":":
        raise SystemExit(f"archive entry must not contain drive prefix: {raw_name!r}")
    trimmed = raw_name[:-1] if (is_dir and raw_name.endswith("/")) else raw_name
    if not trimmed:
        raise SystemExit(f"archive entry has empty path: {raw_name!r}")
    parts = trimmed.split("/")
    for part in parts:
        if part in ("", ".", ".."):
            raise SystemExit(f"archive entry has unsafe path segment: {raw_name!r}")
    return trimmed


def _inspect_zip_archive(archive_path: Path) -> dict[str, tuple[bool, int]]:
    """Validate ZIP names, file types and permission bits consistently."""
    entries: dict[str, tuple[bool, int]] = {}

    with zipfile.ZipFile(archive_path, "r") as zf:
        for info in zf.infolist():
            if info.orig_filename != info.filename:
                raise SystemExit(
                    f"zip archive {archive_path.name} contains an invalid "
                    f"filename: {info.orig_filename!r}"
                )

            mode_bits = (info.external_attr >> 16) & 0xFFFF
            kind = stat.S_IFMT(mode_bits)

            if stat.S_ISLNK(mode_bits):
                raise SystemExit(
                    f"zip archive {archive_path.name} contains symlink "
                    f"entry: {info.filename!r}"
                )

            is_dir = info.is_dir()
            expected_kind = stat.S_IFDIR if is_dir else stat.S_IFREG

            if kind not in (0, expected_kind):
                raise SystemExit(
                    f"zip archive {archive_path.name} contains inconsistent "
                    f"entry type: {info.filename!r}"
                )

            if is_dir and info.file_size != 0:
                raise SystemExit(
                    f"zip archive {archive_path.name} contains non-empty "
                    f"directory entry: {info.filename!r}"
                )

            clean = _validate_archive_entry_path(
                info.filename,
                is_dir=is_dir,
            )

            if clean in entries:
                raise SystemExit(
                    f"zip archive {archive_path.name} contains duplicate "
                    f"entry: {clean!r}"
                )

            entries[clean] = (is_dir, stat.S_IMODE(mode_bits))

    return entries


def _inspect_targz_archive(archive_path: Path) -> dict[str, tuple[bool, int]]:
    """Return {rel_path: (is_dir, posix_mode)} after strict safety validation."""
    entries: dict[str, tuple[bool, int]] = {}
    with tarfile.open(archive_path, "r:gz") as tf:
        for member in tf.getmembers():
            if member.issym() or member.islnk():
                raise SystemExit(
                    f"tar archive {archive_path.name} contains link entry: {member.name!r}"
                )
            if not (member.isdir() or member.isreg()):
                raise SystemExit(
                    f"tar archive {archive_path.name} contains special entry: {member.name!r}"
                )
            is_dir = member.isdir()
            clean = _validate_archive_entry_path(member.name, is_dir=is_dir)
            if clean in entries:
                raise SystemExit(
                    f"tar archive {archive_path.name} contains duplicate entry: {clean!r}"
                )
            entries[clean] = (is_dir, stat.S_IMODE(member.mode))
    return entries


def _read_archive_member_bytes(
    archive_path: Path, target_rel_paths: tuple[str, ...]
) -> dict[str, bytes]:
    wanted = set(target_rel_paths)
    out: dict[str, bytes] = {}
    if archive_path.name.endswith(".zip"):
        with zipfile.ZipFile(archive_path, "r") as zf:
            for info in zf.infolist():
                if info.filename in wanted:
                    out[info.filename] = zf.read(info.filename)
    else:
        with tarfile.open(archive_path, "r:gz") as tf:
            for member in tf.getmembers():
                if member.isreg() and member.name in wanted:
                    fp = tf.extractfile(member)
                    if fp is not None:
                        out[member.name] = fp.read()
    return out


def _load_expected_notice_bytes(root: Path) -> bytes:
    notice_path = validate_regular_file(root / "NOTICE", label="NOTICE")
    raw = notice_path.read_bytes()
    if b"\r" in raw:
        raise SystemExit(f"{notice_path} must use LF-only line endings")
    return raw


def _verify_legal_archive_contents(
    archive_name: str,
    expected_root: str,
    file_bytes: dict[str, bytes],
    *,
    expected_notice_bytes: bytes | None = None,
) -> None:
    lic_key = f"{expected_root}/LICENSE"
    notice_key = f"{expected_root}/NOTICE"

    lic_raw = file_bytes[lic_key]
    if b"\r" in lic_raw:
        raise SystemExit(
            f"archive {archive_name} entry {lic_key} must use LF-only line endings"
        )
    if sha256_bytes(lic_raw) != APACHE_LICENSE_SHA256:
        raise SystemExit(
            f"archive {archive_name} entry {lic_key} does not match full Apache License Version 2.0 text"
        )

    for rel_lic, expected_sha, label in REQUIRED_LICENSE_FILES:
        entry_key = f"{expected_root}/{rel_lic}"
        lic_item_raw = file_bytes[entry_key]
        if b"\r" in lic_item_raw:
            raise SystemExit(
                f"archive {archive_name} entry {entry_key} must use LF-only line endings"
            )
        if sha256_bytes(lic_item_raw) != expected_sha:
            raise SystemExit(
                f"archive {archive_name} entry {entry_key} does not match verbatim {label} license text"
            )

    notice_raw = file_bytes[notice_key]
    notice_errs = verify_notice_bytes(
        notice_raw,
        label=f"archive {archive_name} entry {notice_key}",
        repo_root=repo_root(),
        expected_notice_bytes=expected_notice_bytes,
    )
    if notice_errs:
        raise SystemExit(notice_errs[0])


def _validate_archive_directories(
    entries: dict[str, tuple[bool, int]],
    allowed_files: set[str],
    *,
    archive_name: str,
) -> None:
    allowed_dirs: set[str] = set()

    for filename in allowed_files:
        parts = filename.split("/")
        for index in range(1, len(parts)):
            allowed_dirs.add("/".join(parts[:index]))

    actual_dirs = {
        name
        for name, (is_dir, _) in entries.items()
        if is_dir
    }

    unexpected = actual_dirs - allowed_dirs
    if unexpected:
        raise SystemExit(
            f"archive {archive_name} unexpected directories: "
            f"{sorted(unexpected)}"
        )


def verify_archive_safety_and_layout(
    archive_path: Path,
    *,
    expected_version: str,
    expected_notice_bytes: bytes | None = None,
) -> dict[str, Any]:
    validate_regular_file(archive_path, label=archive_path.name)
    name = archive_path.name
    if name.endswith(".zip"):
        entries = _inspect_zip_archive(archive_path)
    elif name.endswith(".tar.gz"):
        entries = _inspect_targz_archive(archive_path)
    else:
        raise SystemExit(f"unsupported archive extension: {name!r}")

    if not entries:
        raise SystemExit(f"archive {name} is empty")

    cli_match = CLI_ARCHIVE_RE.match(name)
    web_match = WEB_IDE_ARCHIVE_RE.match(name)

    if cli_match:
        arc_ver = cli_match.group("version")
        arc_plat = cli_match.group("platform")
        arc_ext = cli_match.group("ext")
        expected_ext = "zip" if arc_plat.startswith("windows-") else "tar.gz"
        if arc_ext != expected_ext:
            raise SystemExit(
                f"archive {name} uses wrong extension {arc_ext!r} for {arc_plat!r}"
            )
        if arc_ver != expected_version:
            raise SystemExit(
                f"archive {name} version {arc_ver!r} != expected {expected_version!r}"
            )
        expected_root = f"cuesmith-v{arc_ver}-{arc_plat}"
        for rel in entries:
            top = rel.split("/", 1)[0]
            if top != expected_root:
                raise SystemExit(
                    f"archive {name} entry {rel!r} outside single root {expected_root!r}"
                )

        bin_rel = f"{expected_root}/{binary_name_for_platform(arc_plat)}"
        required_files = [
            bin_rel,
            *(f"{expected_root}/{doc}" for doc in COMMON_ARCHIVE_DOCS),
        ]
        for req in required_files:
            if req not in entries:
                raise SystemExit(f"archive {name} missing required file: {req}")
            is_dir, mode = entries[req]
            if is_dir:
                raise SystemExit(f"archive {name} expected file, found directory: {req}")
            expected_mode = 0o755 if req == bin_rel else 0o644
            if mode != expected_mode:
                raise SystemExit(
                    f"archive {name} entry {req} has mode {oct(mode)}, expected {oct(expected_mode)}"
                )
        actual_files = {
            rel for rel, (is_dir, _) in entries.items() if not is_dir
        }
        if actual_files != set(required_files):
            raise SystemExit(
                f"archive {name} unexpected CLI files: "
                f"{sorted(actual_files ^ set(required_files))}"
            )
        _validate_archive_directories(
            entries,
            set(required_files),
            archive_name=name,
        )
        legal_targets = (
            bin_rel,
            f"{expected_root}/LICENSE",
            f"{expected_root}/NOTICE",
            *(f"{expected_root}/{rel_lic}" for rel_lic, _, _ in REQUIRED_LICENSE_FILES),
        )
        member_bytes = _read_archive_member_bytes(archive_path, legal_targets)
        bin_bytes = member_bytes[bin_rel]
        bin_format = inspect_native_binary_header(bin_bytes, arc_plat)
        bin_sha256 = sha256_bytes(bin_bytes)
        _verify_legal_archive_contents(
            name,
            expected_root,
            member_bytes,
            expected_notice_bytes=expected_notice_bytes,
        )
        return {
            "kind": "cli",
            "platform": arc_plat,
            "binary_sha256": bin_sha256,
            "binary_format": bin_format,
            "binary_size": len(bin_bytes),
            "dynamic_imports": (
                _parse_pe_imports(bin_bytes)
                if arc_plat == "windows-x86_64"
                else None
            ),
        }
    elif web_match:
        arc_ver = web_match.group("version")
        if arc_ver != expected_version:
            raise SystemExit(
                f"web-ide archive {name} version {arc_ver!r} != expected {expected_version!r}"
            )
        expected_root = f"cuesmith-v{arc_ver}-web-ide"
        for rel in entries:
            top = rel.split("/", 1)[0]
            if top != expected_root:
                raise SystemExit(
                    f"web-ide archive {name} entry {rel!r} outside single root {expected_root!r}"
                )
        web_required = (
            "index.html",
            "styles.css",
            "app.js",
            "worker.js",
            "cuesmith-studio.js",
            "build-manifest.json",
            "LICENSE",
            "NOTICE",
            *(rel_lic for rel_lic, _, _ in REQUIRED_LICENSE_FILES),
        )
        for req in web_required:
            req_rel = f"{expected_root}/{req}"
            if req_rel not in entries or entries[req_rel][0]:
                raise SystemExit(f"web-ide archive {name} missing required file: {req_rel}")
        actual_web_files = {
            rel[len(expected_root) + 1 :]
            for rel, (is_dir, _) in entries.items()
            if not is_dir
        }
        allowed_web_files = set(web_required) | {
            "cuesmith-studio.d.ts",
            "moonbit.d.ts",
        }
        extras = actual_web_files - allowed_web_files
        if extras:
            raise SystemExit(f"web-ide archive {name} unexpected files: {sorted(extras)}")

        _validate_archive_directories(
            entries,
            {
                f"{expected_root}/{rel}"
                for rel in actual_web_files
            },
            archive_name=name,
        )
        for rel, (is_dir, mode) in sorted(entries.items()):
            expected_mode = 0o755 if is_dir else 0o644
            if mode != expected_mode:
                raise SystemExit(
                    f"web-ide archive {name} entry {rel} has mode {oct(mode)}, expected {oct(expected_mode)}"
                )
        read_targets = tuple(
            f"{expected_root}/{req}" for req in sorted(actual_web_files)
        )
        member_bytes = _read_archive_member_bytes(archive_path, read_targets)
        _verify_legal_archive_contents(
            name,
            expected_root,
            member_bytes,
            expected_notice_bytes=expected_notice_bytes,
        )
        manifest_raw = member_bytes[f"{expected_root}/build-manifest.json"]
        try:
            web_manifest = json.loads(manifest_raw.decode("utf-8"))
        except Exception as exc:
            raise SystemExit(
                f"web-ide archive {name} has invalid build-manifest.json: {exc}"
            ) from exc
        if not isinstance(web_manifest, dict):
            raise SystemExit(f"web-ide archive {name} manifest must be an object")

        web_commit = web_manifest.get("git_commit")
        validate_release_provenance(
            web_manifest,
            version=expected_version,
            commit=web_commit,
            target="js",
            label=f"web-ide archive {name}",
        )

        files_map = web_manifest.get("files")
        expected_files = actual_web_files - {"build-manifest.json"}
        if not isinstance(files_map, dict) or set(files_map) != expected_files:
            raise SystemExit(f"web-ide archive {name} manifest inventory mismatch")

        for req in sorted(expected_files):
            entry = files_map.get(req)
            if not isinstance(entry, dict):
                raise SystemExit(
                    f"web-ide archive {name} build-manifest missing entry for {req!r}"
                )
            actual_raw = member_bytes[f"{expected_root}/{req}"]
            if entry.get("sha256") != sha256_bytes(actual_raw) or entry.get("bytes") != len(actual_raw):
                raise SystemExit(
                    f"web-ide archive {name} entry {req!r} does not match build-manifest.json SHA-256/bytes"
                )
        return {"kind": "web-ide", "commit": web_commit}
    raise SystemExit(f"unrecognized release archive: {name}")


def validate_build_info_record(
    data: Any,
    *,
    source_label: str,
    expected_platform: str | None = None,
) -> dict[str, Any]:
    if not isinstance(data, dict):
        raise SystemExit(f"{source_label}: build-info must be a JSON object")
    for key in REQUIRED_BUILD_INFO_KEYS:
        if key not in data:
            raise SystemExit(f"{source_label}: missing required key {key!r}")
    for str_key in (
        "version",
        "commit",
        "platform",
        "archive",
        "sha256",
        "binary_sha256",
        "binary_format",
        "toolchain",
        "built_at_utc",
    ):
        val = data[str_key]
        if not isinstance(val, str) or not val.strip():
            raise SystemExit(f"{source_label}: {str_key!r} must be a non-empty string")
    if data["platform"] not in SUPPORTED_PLATFORMS:
        raise SystemExit(f"{source_label}: unsupported platform {data['platform']!r}")
    if expected_platform is not None and data["platform"] != expected_platform:
        raise SystemExit(
            f"{source_label}: platform {data['platform']!r} != filename platform {expected_platform!r}"
        )
    if not SEMVER_RE.match(data["version"]):
        raise SystemExit(f"{source_label}: invalid version {data['version']!r}")
    if not re.match(r"^[0-9a-f]{64}$", data["sha256"]):
        raise SystemExit(f"{source_label}: invalid sha256 {data['sha256']!r}")
    if not re.match(r"^[0-9a-f]{64}$", data["binary_sha256"]):
        raise SystemExit(f"{source_label}: invalid binary_sha256 {data['binary_sha256']!r}")
    if not isinstance(data["link_inputs"], dict):
        raise SystemExit(f"{source_label}: 'link_inputs' must be a JSON object")
    if not isinstance(data["bytes"], int) or isinstance(data["bytes"], bool) or data["bytes"] <= 0:
        raise SystemExit(f"{source_label}: 'bytes' must be a positive integer")
    expected_arc = archive_name_for(data["version"], data["platform"])
    if data["archive"] != expected_arc:
        raise SystemExit(
            f"{source_label}: archive {data['archive']!r} != expected {expected_arc!r}"
        )
    validate_release_provenance(
        data,
        version=data["version"],
        commit=data["commit"],
        target="native",
        label=source_label,
    )
    _validate_link_inputs(data, source_label)

    if type(data.get("binary_size")) is not int or data["binary_size"] <= 0:
        raise SystemExit(f"{source_label}: invalid binary_size")
    if data.get("toolchain_all") != data["moon_version_all"]:
        raise SystemExit(f"{source_label}: inconsistent toolchain_all")
    if data["toolchain"] != data["moon_version_all"][0]:
        raise SystemExit(f"{source_label}: inconsistent toolchain")
    return data


def _load_json_file(path: Path) -> Any:
    validate_regular_file(path, label=path.name)
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise SystemExit(f"invalid JSON in {path}: {exc}") from exc


def _list_release_archives(directory: Path) -> list[Path]:
    archives: list[Path] = []
    for child in sorted(directory.iterdir(), key=lambda p: p.name):
        if child.name.endswith((".zip", ".tar.gz")):
            validate_regular_file(child, label=child.name)
            archives.append(child)
        elif child.name.startswith("cuesmith-v"):
            raise SystemExit(
                f"unexpected release asset: {child.name!r}"
            )
    return archives


def _validate_link_inputs(data: dict[str, Any], label: str) -> None:
    platform_name = data.get("platform")
    link = data.get("link_inputs")
    if not isinstance(link, dict):
        raise SystemExit(f"{label}: missing link_inputs")

    imports = link.get("dynamic_imports")
    if (
        not isinstance(imports, list)
        or not imports
        or not all(isinstance(name, str) and name.strip() for name in imports)
        or imports != sorted(set(imports))
    ):
        raise SystemExit(f"{label}: invalid dynamic_imports")

    if (
        link.get("tinycc_dynamic_dependency") is not False
        or any("tcc" in name.lower() for name in imports)
    ):
        raise SystemExit(f"{label}: TinyCC dependency is present or unverified")

    for empty_list_key in (
        "rpaths",
        "unresolved_dynamic_imports",
        "unexpected_dynamic_imports",
    ):
        val = link.get(empty_list_key)
        if not isinstance(val, list) or len(val) != 0:
            raise SystemExit(
                f"{label}: {empty_list_key!r} must be an empty list (got {val!r})"
            )

    if platform_name == "windows-x86_64":
        expected = {
            "io_native.obj": ["LIBCMT"],
            "__moonbit_link_core__/cuesmith.obj": ["LIBCMT"],
        }
        if link.get("dynamic_linker_check") != "pe-imports+msvc-defaultlib":
            raise SystemExit(f"{label}: missing Windows dynamic_linker_check")
        if link.get("crt_mode") != "msvc-static-libcmt (/MT)":
            raise SystemExit(f"{label}: expected MSVC /MT")
        if link.get("msvc_defaultlibs") != expected:
            raise SystemExit(f"{label}: invalid MSVC object evidence")
        if "kernel32.dll" not in {name.lower() for name in imports}:
            raise SystemExit(f"{label}: missing Windows system imports")
        if any(is_windows_dynamic_crt_import(name) for name in imports):
            raise SystemExit(f"{label}: dynamic CRT conflicts with /MT evidence")

    elif platform_name in ("linux-x86_64", "linux-arm64"):
        if link.get("dynamic_linker_check") != "readelf+ldd":
            raise SystemExit(f"{label}: missing Linux readelf+ldd dynamic_linker_check")
        if link.get("crt_mode") != "system-dynamic-libc":
            raise SystemExit(f"{label}: unexpected Linux CRT mode")
        if not any(name.startswith("libc.so") for name in imports):
            raise SystemExit(f"{label}: missing Linux libc dependency")
        non_sys = [name for name in imports if not is_allowed_linux_dynamic_import(name)]
        if non_sys:
            raise SystemExit(f"{label}: unexpected non-system Linux imports: {non_sys}")

    elif platform_name == "macos-arm64":
        if link.get("dynamic_linker_check") != "otool-L+otool-l":
            raise SystemExit(f"{label}: missing macOS otool-L+otool-l dynamic_linker_check")
        if link.get("crt_mode") != "system-dynamic-libSystem":
            raise SystemExit(f"{label}: unexpected macOS CRT mode")
        if not any("libSystem" in name for name in imports):
            raise SystemExit(f"{label}: missing macOS libSystem dependency")
        non_sys = [name for name in imports if not is_allowed_macos_dynamic_import(name)]
        if non_sys:
            raise SystemExit(f"{label}: unexpected non-system macOS imports: {non_sys}")

    else:
        raise SystemExit(f"{label}: unsupported link platform")

    compiler = data.get("c_compiler")
    if not isinstance(compiler, str) or compiler.strip() in ("", "unknown"):
        raise SystemExit(f"{label}: missing compiler evidence")


def _validate_build_manifest_for_binary(
    manifest_path: Path,
    *,
    expected_version: str,
    expected_commit: str,
    expected_platform: str,
    actual_binary_sha256: str,
    actual_binary_format: str,
    actual_binary_size: int,
    actual_binary_name: str,
    actual_binary_imports: list[str] | None,
) -> dict[str, Any]:
    data = _load_json_file(manifest_path)
    if not isinstance(data, dict):
        raise SystemExit(f"build manifest must be a JSON object: {manifest_path}")
    if data.get("schema_version") != 1:
        raise SystemExit(f"{manifest_path}: unsupported schema_version {data.get('schema_version')!r}")
    if data.get("platform") != expected_platform:
        raise SystemExit(
            f"{manifest_path}: manifest platform {data.get('platform')!r} != target {expected_platform!r}"
        )
    if data.get("version") != expected_version:
        raise SystemExit(
            f"{manifest_path}: manifest version {data.get('version')!r} != expected {expected_version!r}"
        )
    if data.get("git_commit") != expected_commit:
        raise SystemExit(
            f"{manifest_path}: manifest git_commit {data.get('git_commit')!r} != expected {expected_commit!r} "
            "(refusing to stamp current commit onto a binary built from another commit)"
        )
    if data.get("binary_sha256") != actual_binary_sha256:
        raise SystemExit(
            f"{manifest_path}: binary SHA-256 mismatch: manifest={data.get('binary_sha256')!r}, "
            f"actual={actual_binary_sha256!r}"
        )
    if data.get("binary_format") != actual_binary_format:
        raise SystemExit(
            f"{manifest_path}: binary format {data.get('binary_format')!r} != {actual_binary_format!r}"
        )
    validate_release_provenance(
        data,
        version=expected_version,
        commit=expected_commit,
        target="native",
        label=str(manifest_path),
    )

    if data.get("binary_name") != actual_binary_name:
        raise SystemExit(f"{manifest_path}: binary_name mismatch")

    if (
        type(data.get("binary_size")) is not int
        or data["binary_size"] != actual_binary_size
    ):
        raise SystemExit(f"{manifest_path}: binary_size mismatch")

    _validate_link_inputs(data, str(manifest_path))

    if (
        actual_binary_imports is not None
        and data["link_inputs"]["dynamic_imports"] != actual_binary_imports
    ):
        raise SystemExit(f"{manifest_path}: PE import evidence mismatch")

    return data


def require_clean_packaging_checkout(
    root: Path,
    expected_commit: str,
) -> None:
    actual_commit, dirty = git_build_identity(root)

    if actual_commit != expected_commit:
        raise SystemExit(
            f"packaging checkout changed: expected {expected_commit}, "
            f"got {actual_commit}"
        )

    if dirty:
        raise SystemExit(
            "packaging requires a clean checkout, including untracked files"
        )


def package_release(
    *,
    root: Path,
    out_dir: Path,
    plat: str | None = None,
    binary_path: Path | None = None,
    build_manifest_path: Path | None = None,
    version_override: str | None = None,
    commit_override: str | None = None,
    toolchain_override: str | None = None,
    enforce_clean_checkout: bool = False,
) -> dict[str, Any]:
    target_plat = validate_platform(plat)
    validate_dir_path(out_dir, must_exist=False)
    version = version_override or read_moon_mod_version(root)
    if not SEMVER_RE.match(version):
        raise SystemExit(f"invalid version {version!r}")
    commit = commit_override or detect_git_commit(root)

    if binary_path is not None:
        resolved_bin = validate_regular_file(binary_path, label="--binary")
    else:
        resolved_bin = _build_native_via_build_cli(target_plat)

    manifest_file = (
        build_manifest_path
        if build_manifest_path is not None
        else Path(f"{resolved_bin}.build-manifest.json")
    )
    if not manifest_file.is_file():
        raise SystemExit(
            f"missing build provenance manifest for {resolved_bin}: expected {manifest_file} "
            "(build with scripts/build_cli.py or pass --build-manifest)"
        )

    _, entries, bin_sha256, bin_format = _collect_archive_payload(
        root, version, target_plat, resolved_bin
    )
    binary_member = f"cuesmith-v{version}-{target_plat}/{binary_name_for_platform(target_plat)}"
    binary_bytes = next(
        payload
        for name, payload, _ in entries
        if name == binary_member and payload is not None
    )
    manifest = _validate_build_manifest_for_binary(
        manifest_file,
        expected_version=version,
        expected_commit=commit,
        expected_platform=target_plat,
        actual_binary_sha256=bin_sha256,
        actual_binary_format=bin_format,
        actual_binary_size=len(binary_bytes),
        actual_binary_name=resolved_bin.name,
        actual_binary_imports=(
            _parse_pe_imports(binary_bytes)
            if target_plat == "windows-x86_64"
            else None
        ),
    )
    moon_ver_all = manifest.get("moon_version_all")
    manifest_toolchain = (
        moon_ver_all[0]
        if isinstance(moon_ver_all, list) and moon_ver_all and isinstance(moon_ver_all[0], str)
        else ""
    )
    toolchain = toolchain_override or manifest_toolchain
    if toolchain != manifest_toolchain:
        raise SystemExit("toolchain override conflicts with build manifest")

    legal_payload = {
        name: payload
        for name, payload, _ in entries
        if payload is not None
    }
    _verify_legal_archive_contents(
        "pending CLI release",
        f"cuesmith-v{version}-{target_plat}",
        legal_payload,
        expected_notice_bytes=_load_expected_notice_bytes(root),
    )

    arc_name = archive_name_for(version, target_plat)
    if target_plat.startswith("windows-"):
        arc_bytes = build_deterministic_zip_bytes(entries)
    else:
        arc_bytes = build_deterministic_targz_bytes(entries)

    digest = sha256_bytes(arc_bytes)
    byte_len = len(arc_bytes)
    arc_path = out_dir / arc_name

    if enforce_clean_checkout:
        require_clean_packaging_checkout(root, commit)

    atomic_write_bytes(arc_path, arc_bytes)

    build_info = {
        "schema_version": manifest["schema_version"],
        "git_commit": manifest["git_commit"],
        "git_dirty": manifest["git_dirty"],
        "mode": manifest["mode"],
        "target": manifest["target"],
        "build_command": manifest["build_command"],
        "moon_version_all": manifest["moon_version_all"],
        "binary_size": manifest["binary_size"],
        "version": version,
        "commit": commit,
        "platform": target_plat,
        "archive": arc_name,
        "sha256": digest,
        "bytes": byte_len,
        "binary_sha256": bin_sha256,
        "binary_format": bin_format,
        "toolchain": toolchain,
        "toolchain_all": moon_ver_all if isinstance(moon_ver_all, list) else [],
        "moon_core_notice_sha256": manifest.get("moon_core_notice_sha256", ""),
        "c_compiler": manifest.get("c_compiler", "unknown"),
        "link_inputs": manifest["link_inputs"],
        "built_at_utc": manifest.get("built_at_utc") or utc_now_iso(),
    }
    build_info_path = out_dir / f"build-info-{target_plat}.json"
    atomic_write_text(
        build_info_path, json.dumps(build_info, indent=2, sort_keys=True) + "\n"
    )

    sums_path = out_dir / "SHA256SUMS"
    atomic_write_text(sums_path, format_sha256sums([(digest, arc_name)]))

    return {
        "archive": str(arc_path),
        "build_info": str(build_info_path),
        "sha256sums": str(sums_path),
        "meta": build_info,
    }


def merge_release_dir(
    merge_dir: Path,
    *,
    root: Path,
    version_override: str | None = None,
) -> dict[str, Any]:
    validate_dir_path(merge_dir, must_exist=True)
    expected_version = version_override or read_moon_mod_version(root)

    per_plat_files = sorted(
        (
            p
            for p in merge_dir.iterdir()
            if p.name.startswith("build-info-") and p.name.endswith(".json")
        ),
        key=lambda p: p.name,
    )
    if not per_plat_files:
        raise SystemExit(f"no build-info-<platform>.json files found in {merge_dir}")

    platforms_meta: dict[str, dict[str, Any]] = {}
    commits: set[str] = set()
    versions: set[str] = set()

    for path in per_plat_files:
        plat_from_name = path.name[len("build-info-") : -len(".json")]
        raw = _load_json_file(path)
        rec = validate_build_info_record(
            raw, source_label=path.name, expected_platform=plat_from_name
        )
        if rec["version"] != expected_version:
            raise SystemExit(
                f"{path.name}: version {rec['version']!r} != expected {expected_version!r}"
            )
        versions.add(rec["version"])
        commits.add(rec["commit"])
        arc_path = merge_dir / rec["archive"]
        actual_sha, actual_bytes = sha256_file(arc_path)
        if actual_sha != rec["sha256"] or actual_bytes != rec["bytes"]:
            raise SystemExit(
                f"{path.name}: archive {rec['archive']} digest/size mismatch "
                f"(expected {rec['sha256']} / {rec['bytes']}, got {actual_sha} / {actual_bytes})"
            )
        platforms_meta[rec["platform"]] = rec

    if len(commits) != 1:
        raise SystemExit(f"inconsistent commits across build-info-*.json: {sorted(commits)}")
    if len(versions) != 1:
        raise SystemExit(f"inconsistent versions across build-info-*.json: {sorted(versions)}")

    # Verify any partial SHA256SUMS-* files before merging.
    for partial in sorted(
        (p for p in merge_dir.iterdir() if p.name.startswith("SHA256SUMS-")),
        key=lambda p: p.name,
    ):
        for expected_sha, fname in parse_sha256sums(partial):
            target = merge_dir / fname
            actual_sha, _ = sha256_file(target)
            if actual_sha != expected_sha:
                raise SystemExit(
                    f"{partial.name}: checksum mismatch for {fname} "
                    f"(expected {expected_sha}, got {actual_sha})"
                )

    archives = _list_release_archives(merge_dir)
    if not archives:
        raise SystemExit(f"no release archives found in {merge_dir}")

    expected_notice_bytes = _load_expected_notice_bytes(root)
    for arc in archives:
        if WEB_IDE_ARCHIVE_RE.match(arc.name):
            web_insp = verify_archive_safety_and_layout(
                arc,
                expected_version=expected_version,
                expected_notice_bytes=expected_notice_bytes,
            )
            commits.add(web_insp["commit"])

    if len(commits) != 1:
        raise SystemExit(
            f"inconsistent commits across build-info-*.json and web-ide archive: {sorted(commits)}"
        )

    sums_entries: list[tuple[str, str]] = []
    archives_meta: dict[str, dict[str, Any]] = {}
    for arc in archives:
        digest, byte_len = sha256_file(arc)
        sums_entries.append((digest, arc.name))
        archives_meta[arc.name] = {"sha256": digest, "bytes": byte_len}

    merged_build_info = {
        "version": next(iter(versions)),
        "commit": next(iter(commits)),
        "generated_at_utc": utc_now_iso(),
        "platforms": {k: platforms_meta[k] for k in sorted(platforms_meta)},
        "archives": {k: archives_meta[k] for k in sorted(archives_meta)},
    }
    build_info_path = merge_dir / "build-info.json"
    atomic_write_text(
        build_info_path, json.dumps(merged_build_info, indent=2, sort_keys=True) + "\n"
    )

    sums_path = merge_dir / "SHA256SUMS"
    atomic_write_text(sums_path, format_sha256sums(sums_entries))

    return {
        "build_info": str(build_info_path),
        "sha256sums": str(sums_path),
        "platforms": sorted(platforms_meta),
        "archives": sorted(archives_meta),
    }


def verify_release_dir(
    verify_dir: Path,
    *,
    root: Path,
    version_override: str | None = None,
    commit_override: str | None = None,
) -> dict[str, Any]:
    validate_dir_path(verify_dir, must_exist=True)
    expected_version = version_override or read_moon_mod_version(root)

    sums_path = verify_dir / "SHA256SUMS"
    sum_entries = parse_sha256sums(sums_path)
    sum_map: dict[str, str] = {}
    size_map: dict[str, int] = {}
    for expected_sha, fname in sum_entries:
        target = verify_dir / fname
        actual_sha, actual_bytes = sha256_file(target)
        if actual_sha != expected_sha:
            raise SystemExit(
                f"SHA256SUMS mismatch for {fname}: expected {expected_sha}, got {actual_sha}"
            )
        sum_map[fname] = actual_sha
        size_map[fname] = actual_bytes

    # Also verify any SHA256SUMS-* auxiliary files if present.
    for partial in sorted(
        (p for p in verify_dir.iterdir() if p.name.startswith("SHA256SUMS-")),
        key=lambda p: p.name,
    ):
        for expected_sha, fname in parse_sha256sums(partial):
            target = verify_dir / fname
            actual_sha, _ = sha256_file(target)
            if actual_sha != expected_sha:
                raise SystemExit(
                    f"{partial.name} mismatch for {fname}: expected {expected_sha}, got {actual_sha}"
                )
            if fname not in sum_map:
                raise SystemExit(
                    f"{fname} from {partial.name} is missing from unified SHA256SUMS"
                )

    archives = _list_release_archives(verify_dir)
    if not archives:
        raise SystemExit(f"no release archives found in {verify_dir}")
    expected_notice_bytes = _load_expected_notice_bytes(root)
    archive_inspections: dict[str, dict[str, Any]] = {}
    for arc in archives:
        if arc.name not in sum_map:
            raise SystemExit(f"archive {arc.name} is not covered by SHA256SUMS")
        archive_inspections[arc.name] = verify_archive_safety_and_layout(
            arc,
            expected_version=expected_version,
            expected_notice_bytes=expected_notice_bytes,
        )

    per_plat_files = sorted(
        (
            p
            for p in verify_dir.iterdir()
            if p.name.startswith("build-info-") and p.name.endswith(".json")
        ),
        key=lambda p: p.name,
    )
    merged_file = verify_dir / "build-info.json"
    if not per_plat_files and not merged_file.exists():
        raise SystemExit(f"no build-info*.json files found in {verify_dir}")

    commits: set[str] = set()
    if commit_override is not None:
        commits.add(commit_override)
    for insp in archive_inspections.values():
        if insp.get("kind") == "web-ide" and isinstance(insp.get("commit"), str):
            commits.add(insp["commit"])
    per_plat_records: dict[str, dict[str, Any]] = {}

    for path in per_plat_files:
        plat_from_name = path.name[len("build-info-") : -len(".json")]
        rec = validate_build_info_record(
            _load_json_file(path),
            source_label=path.name,
            expected_platform=plat_from_name,
        )
        if rec["version"] != expected_version:
            raise SystemExit(
                f"{path.name}: version {rec['version']!r} != expected {expected_version!r}"
            )
        commits.add(rec["commit"])
        arc_name = rec["archive"]
        if arc_name not in sum_map:
            raise SystemExit(f"{path.name}: archive {arc_name!r} missing from SHA256SUMS")
        if sum_map[arc_name] != rec["sha256"] or size_map[arc_name] != rec["bytes"]:
            raise SystemExit(
                f"{path.name}: archive {arc_name!r} metadata does not match SHA256SUMS / disk"
            )
        insp = archive_inspections.get(arc_name, {})
        if insp.get("binary_sha256") != rec["binary_sha256"] or insp.get("binary_format") != rec["binary_format"]:
            raise SystemExit(
                f"{path.name}: packaged binary SHA-256/format in {arc_name!r} does not match build-info"
            )
        if insp.get("binary_size") != rec["binary_size"]:
            raise SystemExit(f"{path.name}: packaged binary size mismatch")
        if (
            insp.get("dynamic_imports") is not None
            and insp["dynamic_imports"] != rec["link_inputs"]["dynamic_imports"]
        ):
            raise SystemExit(f"{path.name}: packaged PE imports mismatch")
        per_plat_records[rec["platform"]] = rec

    if merged_file.exists():
        merged = _load_json_file(merged_file)
        if not isinstance(merged, dict):
            raise SystemExit("build-info.json must be a JSON object")
        for key in ("version", "commit", "generated_at_utc", "platforms", "archives"):
            if key not in merged:
                raise SystemExit(f"build-info.json missing required key {key!r}")
        if merged["version"] != expected_version:
            raise SystemExit(
                f"build-info.json version {merged['version']!r} != expected {expected_version!r}"
            )
        if not isinstance(merged["commit"], str) or not merged["commit"].strip():
            raise SystemExit("build-info.json 'commit' must be a non-empty string")
        commits.add(merged["commit"])
        plats = merged["platforms"]
        if not isinstance(plats, dict) or not plats:
            raise SystemExit("build-info.json 'platforms' must be a non-empty object")
        for pname, prec in plats.items():
            validated = validate_build_info_record(
                prec, source_label=f"build-info.json[{pname}]", expected_platform=pname
            )
            if validated["version"] != expected_version:
                raise SystemExit(
                    f"build-info.json[{pname}] version {validated['version']!r} != {expected_version!r}"
                )
            commits.add(validated["commit"])
            if pname in per_plat_records and per_plat_records[pname] != validated:
                raise SystemExit(
                    f"build-info.json[{pname}] diverges from build-info-{pname}.json"
                )
            arc_name = validated["archive"]
            if arc_name not in sum_map or sum_map[arc_name] != validated["sha256"]:
                raise SystemExit(
                    f"build-info.json[{pname}] archive {arc_name!r} mismatch with SHA256SUMS"
                )
            inspection = archive_inspections.get(arc_name)
            if not inspection or inspection["kind"] != "cli":
                raise SystemExit(f"build-info.json[{pname}] missing CLI archive")
            if (
                size_map[arc_name] != validated["bytes"]
                or inspection["binary_sha256"] != validated["binary_sha256"]
                or inspection["binary_format"] != validated["binary_format"]
                or inspection["binary_size"] != validated["binary_size"]
            ):
                raise SystemExit(f"build-info.json[{pname}] binary metadata mismatch")
            if (
                inspection["dynamic_imports"] is not None
                and inspection["dynamic_imports"]
                != validated["link_inputs"]["dynamic_imports"]
            ):
                raise SystemExit(f"build-info.json[{pname}] PE import mismatch")
        arcs = merged["archives"]
        if not isinstance(arcs, dict):
            raise SystemExit("build-info.json 'archives' must be an object")
        for arc_name, arc_meta in arcs.items():
            if not isinstance(arc_meta, dict) or arc_name not in sum_map:
                raise SystemExit(
                    f"build-info.json archives entry {arc_name!r} missing from SHA256SUMS"
                )
            if arc_meta.get("sha256") != sum_map[arc_name] or arc_meta.get("bytes") != size_map[arc_name]:
                raise SystemExit(
                    f"build-info.json archives entry {arc_name!r} does not match disk"
                )
        for arc_name in sum_map:
            if arc_name not in arcs:
                raise SystemExit(
                    f"build-info.json archives missing entry for {arc_name!r}"
                )

    if set(sum_map) != set(archive_inspections):
        raise SystemExit("SHA256SUMS must cover exactly the release archives")

    actual_cli_platforms = {
        item["platform"]
        for item in archive_inspections.values()
        if item["kind"] == "cli"
    }

    if merged_file.exists():
        expected_archives = {
            archive_name_for(expected_version, platform_name)
            for platform_name in SUPPORTED_PLATFORMS
        }
        expected_archives.add(
            f"cuesmith-v{expected_version}-web-ide.tar.gz"
        )

        if set(archive_inspections) != expected_archives:
            raise SystemExit(
                "merged release requires exactly four CLI archives "
                "and one Web IDE archive"
            )

        if actual_cli_platforms != set(SUPPORTED_PLATFORMS):
            raise SystemExit(
                "merged release requires all four CLI platforms"
            )

        if set(plats) != actual_cli_platforms:
            raise SystemExit("merged build-info platform inventory mismatch")
        if per_plat_records and set(per_plat_records) != set(plats):
            raise SystemExit("partial and merged platform inventories differ")
    elif set(per_plat_records) != actual_cli_platforms:
        raise SystemExit("CLI archive lacks matching platform metadata")

    if len(commits) != 1:
        raise SystemExit(f"inconsistent commit values across release metadata: {sorted(commits)}")

    return {
        "verified_archives": sorted(sum_map),
        "version": expected_version,
        "commit": next(iter(commits)),
        "sha256_map": sum_map,
    }


def _build_isolated_smoke_env(work_dir: Path) -> dict[str, str]:
    """Build a minimal isolated environment stripped of MoonBit/build/linker paths."""
    home_dir = work_dir / "home"
    tmp_dir = work_dir / "tmp"
    home_dir.mkdir(parents=True, exist_ok=True)
    tmp_dir.mkdir(parents=True, exist_ok=True)

    if os.name == "nt":
        env: dict[str, str] = {}
        for key in (
            "SYSTEMROOT",
            "WINDIR",
            "COMSPEC",
            "SYSTEMDRIVE",
            "PATHEXT",
            "OS",
            "NUMBER_OF_PROCESSORS",
            "PROCESSOR_ARCHITECTURE",
        ):
            val = os.environ.get(key)
            if val:
                env[key] = val
        sys_root = env.get("SYSTEMROOT") or env.get("WINDIR") or r"C:\Windows"
        env["SYSTEMROOT"] = sys_root
        env["PATH"] = f"{sys_root}\\System32;{sys_root}"
        env["TEMP"] = str(tmp_dir)
        env["TMP"] = str(tmp_dir)
        env["USERPROFILE"] = str(home_dir)
        return env

    return {
        "PATH": "/usr/bin:/bin",
        "HOME": str(home_dir),
        "TMPDIR": str(tmp_dir),
        "LC_ALL": "C",
    }


def _encode_lsp_frame(payload: dict[str, Any]) -> bytes:
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    return f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body


def _decode_lsp_frames(raw: bytes) -> list[dict[str, Any]]:
    messages: list[dict[str, Any]] = []
    pos = 0
    total = len(raw)
    while pos < total:
        sep = raw.find(b"\r\n\r\n", pos)
        if sep == -1:
            raise SystemExit(f"truncated LSP header in smoke output: {raw[pos:pos+120]!r}")
        header_block = raw[pos:sep].decode("ascii", errors="replace")
        content_len: int | None = None
        for line in header_block.split("\r\n"):
            if line.lower().startswith("content-length:"):
                content_len = int(line.split(":", 1)[1].strip())
        if content_len is None or content_len < 0:
            raise SystemExit(f"missing Content-Length in LSP smoke output: {header_block!r}")
        body_start = sep + 4
        body_end = body_start + content_len
        if body_end > total:
            raise SystemExit(
                f"truncated LSP body in smoke output: need {content_len} bytes, have {total - body_start}"
            )
        messages.append(json.loads(raw[body_start:body_end].decode("utf-8")))
        pos = body_end
    return messages


def smoke_extracted_cli_archive(
    archive_path: Path,
    *,
    expected_version: str,
    expected_notice_bytes: bytes | None = None,
    expected_sha256: str | None = None,
    timeout: float = 30.0,
) -> dict[str, Any]:
    """Verify, safely extract, and smoke-test a packaged CLI release archive in isolation."""
    validate_regular_file(archive_path, label=archive_path.name)
    if expected_sha256 is not None:
        actual_sha, _ = sha256_file(archive_path)
        if actual_sha != expected_sha256:
            raise SystemExit(
                f"archive {archive_path.name} SHA-256 mismatch before smoke: "
                f"expected {expected_sha256}, got {actual_sha}"
            )

    insp = verify_archive_safety_and_layout(
        archive_path,
        expected_version=expected_version,
        expected_notice_bytes=expected_notice_bytes,
    )
    if insp.get("kind") != "cli":
        raise SystemExit(
            f"smoke_extracted_cli_archive requires a CLI archive, got {archive_path.name!r}"
        )

    arc_plat = str(insp["platform"])
    host_plat = detect_host_platform()
    if arc_plat != host_plat:
        raise SystemExit(
            f"refusing to execute non-host CLI archive {archive_path.name!r} "
            f"(archive platform {arc_plat!r} != host {host_plat!r})"
        )

    with tempfile.TemporaryDirectory(prefix="cuesmith_smoke_cli_") as td:
        tmp_path = Path(td)
        extract_dir = tmp_path / "extract"
        work_dir = tmp_path / "work"
        extract_dir.mkdir(parents=True, exist_ok=True)
        work_dir.mkdir(parents=True, exist_ok=True)

        try:
            if archive_path.name.endswith(".zip"):
                safe_extract_zip(archive_path, extract_dir, preserve_mode=True)
            else:
                safe_extract_tar(
                    archive_path.read_bytes(),
                    extract_dir,
                    label=archive_path.name,
                    preserve_mode=True,
                    tar_mode="r:gz",
                )
        except Exception as exc:
            raise SystemExit(
                f"safe extraction failed for {archive_path.name}: {exc}"
            ) from exc

        top_dir = f"cuesmith-v{expected_version}-{arc_plat}"
        bin_path = (extract_dir / top_dir / binary_name_for_platform(arc_plat)).resolve()
        validate_regular_file(bin_path, label="extracted CLI binary")

        actual_bin_sha, _ = sha256_file(bin_path)
        if actual_bin_sha != insp["binary_sha256"]:
            raise SystemExit(
                f"extracted binary SHA-256 mismatch for {archive_path.name}"
            )

        if os.name == "posix":
            mode_bits = stat.S_IMODE(bin_path.stat().st_mode)
            if (mode_bits & 0o111) != 0o111:
                raise SystemExit(
                    f"extracted Unix binary {bin_path.name} lacks executable permission bits "
                    f"(mode={oct(mode_bits)}; refusing to mask with chmod)"
                )

        smoke_env = _build_isolated_smoke_env(work_dir)

        def _run_smoke(args: list[str], *, stdin_bytes: bytes | None = None) -> subprocess.CompletedProcess[bytes]:
            try:
                return subprocess.run(
                    [str(bin_path), *args],
                    input=stdin_bytes,
                    cwd=str(work_dir),
                    env=smoke_env,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    timeout=timeout,
                )
            except subprocess.TimeoutExpired as exc:
                raise SystemExit(
                    f"extracted CLI smoke command {args!r} timed out after {timeout}s"
                ) from exc

        passed_checks: list[str] = []

        # 1. version
        p_ver = _run_smoke(["version"])
        expected_ver_bytes = f"cuesmith {expected_version}\n".encode("utf-8")
        if p_ver.returncode != 0 or p_ver.stdout != expected_ver_bytes or p_ver.stderr != b"":
            raise SystemExit(
                f"extracted CLI `version` smoke failed: rc={p_ver.returncode}, "
                f"stdout={p_ver.stdout!r}, stderr={p_ver.stderr!r}"
            )
        passed_checks.append("version")

        # 2. eval -
        p_eval = _run_smoke(["eval", "-"], stdin_bytes=b"a: 1\nb: a + 2\n")
        if p_eval.returncode != 0 or p_eval.stderr != b"" or b"b: 3" not in p_eval.stdout:
            raise SystemExit(
                f"extracted CLI `eval -` smoke failed: rc={p_eval.returncode}, "
                f"stdout={p_eval.stdout!r}, stderr={p_eval.stderr!r}"
            )
        passed_checks.append("eval")

        # 3. export -
        p_exp = _run_smoke(["export", "-"], stdin_bytes=b"a: 1\nb: a + 2\n")
        if p_exp.returncode != 0 or p_exp.stderr != b"":
            raise SystemExit(
                f"extracted CLI `export -` smoke failed: rc={p_exp.returncode}, stderr={p_exp.stderr!r}"
            )
        try:
            exp_obj = json.loads(p_exp.stdout.decode("utf-8"))
        except Exception as exc:
            raise SystemExit(f"extracted CLI `export -` produced invalid JSON: {exc}") from exc
        if exp_obj != {"a": 1, "b": 3}:
            raise SystemExit(f"extracted CLI `export -` mismatch: {exp_obj!r}")
        passed_checks.append("export")

        # 4. vet positive & negative
        (work_dir / "schema.cue").write_text("port: int & >=1 & <=65535\n", encoding="utf-8", newline="\n")
        (work_dir / "valid.json").write_text('{"port": 8080}\n', encoding="utf-8", newline="\n")
        (work_dir / "invalid.json").write_text('{"port": 99999}\n', encoding="utf-8", newline="\n")

        p_vet_ok = _run_smoke(["vet", "schema.cue", "valid.json"])
        if p_vet_ok.returncode != 0 or p_vet_ok.stderr != b"":
            raise SystemExit(
                f"extracted CLI `vet` positive smoke failed: rc={p_vet_ok.returncode}, stderr={p_vet_ok.stderr!r}"
            )
        p_vet_bad = _run_smoke(["vet", "schema.cue", "invalid.json"])
        if p_vet_bad.returncode != 1 or not (p_vet_bad.stderr or p_vet_bad.stdout):
            raise SystemExit(
                f"extracted CLI `vet` negative smoke failed: rc={p_vet_bad.returncode}, "
                f"stdout={p_vet_bad.stdout!r}, stderr={p_vet_bad.stderr!r}"
            )
        passed_checks.extend(["vet_valid", "vet_invalid"])

        # 5. fmt -
        p_fmt = _run_smoke(["fmt", "-"], stdin_bytes=b"x:1+2\n")
        if p_fmt.returncode != 0 or p_fmt.stderr != b"" or p_fmt.stdout != b"x: 1 + 2\n":
            raise SystemExit(
                f"extracted CLI `fmt -` smoke failed: rc={p_fmt.returncode}, "
                f"stdout={p_fmt.stdout!r}, stderr={p_fmt.stderr!r}"
            )
        passed_checks.append("fmt")

        # 6. lsp initialize / shutdown / exit + serverInfo.version
        lsp_input = b"".join(
            (
                _encode_lsp_frame({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}}),
                _encode_lsp_frame({"jsonrpc": "2.0", "method": "initialized", "params": {}}),
                _encode_lsp_frame({"jsonrpc": "2.0", "id": 2, "method": "shutdown", "params": None}),
                _encode_lsp_frame({"jsonrpc": "2.0", "method": "exit", "params": None}),
            )
        )
        p_lsp = _run_smoke(["lsp"], stdin_bytes=lsp_input)
        if p_lsp.returncode != 0:
            raise SystemExit(
                f"extracted CLI `lsp` smoke failed: rc={p_lsp.returncode}, stderr={p_lsp.stderr!r}"
            )
        lsp_msgs = _decode_lsp_frames(p_lsp.stdout)
        by_id = {m.get("id"): m for m in lsp_msgs if "id" in m}
        init_msg = by_id.get(1)
        shut_msg = by_id.get(2)
        if (
            not isinstance(init_msg, dict)
            or "error" in init_msg
            or not isinstance(init_msg.get("result"), dict)
        ):
            raise SystemExit(f"extracted CLI `lsp` missing valid initialize result: {lsp_msgs!r}")
        init_res = init_msg["result"]
        caps = init_res.get("capabilities")
        if not isinstance(caps, dict) or caps.get("hoverProvider") is not True:
            raise SystemExit(
                f"extracted CLI `lsp` capabilities missing hoverProvider: {caps!r}"
            )
        srv_info = init_res.get("serverInfo")
        if (
            not isinstance(srv_info, dict)
            or srv_info.get("name") != "cuesmith-lsp"
            or srv_info.get("version") != expected_version
        ):
            raise SystemExit(
                f"extracted CLI `lsp` serverInfo mismatch: expected version {expected_version!r}, got {srv_info!r}"
            )
        if (
            not isinstance(shut_msg, dict)
            or shut_msg.get("id") != 2
            or "error" in shut_msg
            or "result" not in shut_msg
            or shut_msg["result"] is not None
        ):
            raise SystemExit(f"extracted CLI `lsp` shutdown failed: {shut_msg!r}")
        passed_checks.append("lsp")

        # 7. invalid input (clean exit code 1, no crash)
        p_inv = _run_smoke(["eval", "-"], stdin_bytes=b"a: { invalid\n")
        if p_inv.returncode != 1 or not p_inv.stderr:
            raise SystemExit(
                f"extracted CLI invalid-input smoke failed: rc={p_inv.returncode}, "
                f"stdout={p_inv.stdout!r}, stderr={p_inv.stderr!r}"
            )
        passed_checks.append("invalid_input")

        # 8. diff-schema SARIF driver.version parity
        (work_dir / "old.cue").write_text("a: int\n", encoding="utf-8", newline="\n")
        (work_dir / "new.cue").write_text("a: int\n", encoding="utf-8", newline="\n")
        p_sarif = _run_smoke(["diff-schema", "--format", "sarif", "old.cue", "new.cue"])
        if p_sarif.returncode != 0 or p_sarif.stderr != b"":
            raise SystemExit(
                f"extracted CLI `diff-schema --format sarif` smoke failed: rc={p_sarif.returncode}, stderr={p_sarif.stderr!r}"
            )
        try:
            sarif_doc = json.loads(p_sarif.stdout.decode("utf-8"))
            driver = sarif_doc["runs"][0]["tool"]["driver"]
        except Exception as exc:
            raise SystemExit(f"extracted CLI SARIF output invalid: {exc}") from exc
        if driver.get("name") != "CueSmith" or driver.get("version") != expected_version:
            raise SystemExit(
                f"extracted CLI SARIF driver version mismatch: expected {expected_version!r}, got {driver!r}"
            )
        passed_checks.append("diff_schema_sarif")

        return {
            "archive": archive_path.name,
            "platform": arc_plat,
            "version": expected_version,
            "binary_sha256": actual_bin_sha,
            "checks": passed_checks,
        }


def smoke_extracted_web_ide_archive(
    archive_path: Path,
    *,
    root: Path,
    expected_version: str,
    expected_notice_bytes: bytes | None = None,
    expected_sha256: str | None = None,
    expected_commit: str | None = None,
    timeout: float = 180.0,
) -> dict[str, Any]:
    """Verify, safely extract, and run test_studio.py against the extracted Web IDE archive."""
    validate_regular_file(archive_path, label=archive_path.name)
    if expected_sha256 is not None:
        actual_sha, _ = sha256_file(archive_path)
        if actual_sha != expected_sha256:
            raise SystemExit(
                f"web-ide archive {archive_path.name} SHA-256 mismatch before smoke: "
                f"expected {expected_sha256}, got {actual_sha}"
            )

    insp = verify_archive_safety_and_layout(
        archive_path,
        expected_version=expected_version,
        expected_notice_bytes=expected_notice_bytes,
    )
    if insp.get("kind") != "web-ide":
        raise SystemExit(
            f"smoke_extracted_web_ide_archive requires a web-ide archive, got {archive_path.name!r}"
        )
    if expected_commit is not None and insp.get("commit") != expected_commit:
        raise SystemExit(
            f"web-ide archive {archive_path.name} commit {insp.get('commit')!r} != expected {expected_commit!r}"
        )

    with tempfile.TemporaryDirectory(prefix="cuesmith_smoke_web_ide_") as td:
        extract_dir = Path(td) / "extract"
        extract_dir.mkdir(parents=True, exist_ok=True)
        try:
            safe_extract_tar(
                archive_path.read_bytes(),
                extract_dir,
                label=archive_path.name,
                preserve_mode=True,
                tar_mode="r:gz",
            )
        except Exception as exc:
            raise SystemExit(
                f"safe extraction failed for {archive_path.name}: {exc}"
            ) from exc

        bundle_dir = (extract_dir / f"cuesmith-v{expected_version}-web-ide").resolve()
        if not bundle_dir.is_dir():
            raise SystemExit(
                f"extracted web-ide bundle directory missing: {bundle_dir}"
            )

        test_script = root / "scripts" / "test_studio.py"
        validate_regular_file(test_script, label="scripts/test_studio.py")
        try:
            proc = subprocess.run(
                [sys.executable, str(test_script), "--bundle-dir", str(bundle_dir)],
                cwd=str(root),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=timeout,
            )
        except subprocess.TimeoutExpired as exc:
            raise SystemExit(
                f"extracted web-ide test_studio.py timed out after {timeout}s"
            ) from exc

        if proc.returncode != 0:
            raise SystemExit(
                f"extracted web-ide test_studio.py failed ({proc.returncode}):\n"
                f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
            )

        return {
            "archive": archive_path.name,
            "version": expected_version,
            "commit": insp["commit"],
            "test_studio_passed": True,
        }


def _expect_exit(fn, *args, **kwargs) -> str:
    try:
        fn(*args, **kwargs)
    except SystemExit as exc:
        return str(exc)
    raise AssertionError(f"expected SystemExit from {fn.__name__}")


def _synthetic_notice_bytes() -> bytes:
    return (repo_root() / "NOTICE").read_bytes()


def _write_synthetic_repo(root: Path, *, version: str = "0.1.0") -> None:
    real_root = repo_root()
    license_bytes = load_validated_license_bytes("LICENSE", root=real_root)
    (root / "moon.mod").write_text(
        f'name = "BigSaltyMan/cuesmith"\nversion = "{version}"\n',
        encoding="utf-8",
        newline="\n",
    )
    (root / "LICENSE").write_bytes(license_bytes)
    (root / "NOTICE").write_bytes(_synthetic_notice_bytes())
    (root / "LICENSES").mkdir(parents=True, exist_ok=True)
    for rel_lic, _, _ in REQUIRED_LICENSE_FILES:
        (root / rel_lic).write_bytes(
            load_validated_license_bytes(rel_lic, root=real_root)
        )
    (root / "README.md").write_text("# CueSmith\n", encoding="utf-8", newline="\n")
    (root / "CHANGELOG.md").write_text(
        f"## [{version}]\n", encoding="utf-8", newline="\n"
    )
    (root / "examples" / "editor-lsp" / "vscode").mkdir(parents=True, exist_ok=True)
    (root / "examples" / "editor-lsp" / "neovim").mkdir(parents=True, exist_ok=True)
    (root / "examples" / "editor-lsp" / "README.md").write_text(
        "# Editor LSP\n", encoding="utf-8", newline="\n"
    )
    (root / "examples" / "editor-lsp" / "vscode" / "settings.json").write_text(
        "{}\n", encoding="utf-8", newline="\n"
    )
    (root / "examples" / "editor-lsp" / "neovim" / "cuesmith_lsp.lua").write_text(
        "return {}\n", encoding="utf-8", newline="\n"
    )


def run_self_tests() -> None:
    with tempfile.TemporaryDirectory(prefix="cuesmith_pkg_selftest_") as td:
        tmp = Path(td)
        fake_root = tmp / "repo"
        fake_root.mkdir()
        _write_synthetic_repo(fake_root, version="0.1.0")

        bins_dir = tmp / "bins"
        bins_dir.mkdir()
        commit = "afec3ca000000000000000000000000000000000"

        def _make_fake_pe_x64(tag: bytes) -> bytes:
            buf = bytearray(0x400)
            buf[:2] = b"MZ"
            struct.pack_into("<I", buf, 0x3C, 0x40)
            buf[0x40:0x44] = b"PE\x00\x00"
            struct.pack_into(
                "<HHIIIHH", buf, 0x44,
                0x8664, 1, 0, 0, 0, 240, 0x22,
            )
            optional = 0x58
            struct.pack_into("<H", buf, optional, 0x20B)
            struct.pack_into("<I", buf, optional + 16, 0x1080)
            struct.pack_into("<I", buf, optional + 108, 16)
            struct.pack_into("<II", buf, optional + 120, 0x1000, 40)

            section = optional + 240
            buf[section:section + 8] = b".text\x00\x00\x00"
            struct.pack_into(
                "<IIII", buf, section + 8,
                0x200, 0x1000, 0x200, 0x200,
            )
            struct.pack_into(
                "<IIIII", buf, 0x200,
                0x1060, 0, 0, 0x1040, 0x1050,
            )
            dll = b"KERNEL32.dll\x00"
            buf[0x240:0x240 + len(dll)] = dll
            buf[0x280] = 0xC3
            return bytes(buf) + tag

        def _make_fake_elf(machine: int, tag: bytes) -> bytes:
            buf = bytearray(0x100)
            buf[:7] = b"\x7fELF\x02\x01\x01"
            struct.pack_into("<HHI", buf, 16, 2, machine, 1)
            struct.pack_into("<QQ", buf, 24, 0x400080, 64)
            struct.pack_into("<HHH", buf, 52, 64, 56, 1)
            struct.pack_into(
                "<IIQQQQQQ", buf, 64,
                1, 5, 0, 0x400000, 0x400000,
                len(buf), len(buf), 0x1000,
            )
            return bytes(buf) + tag

        def _make_fake_macho_arm64(tag: bytes) -> bytes:
            buf = bytearray(0x80)
            struct.pack_into(
                "<IIIIIIII", buf, 0,
                0xFEEDFACF, 0x0100000C, 0, 2, 1, 24, 0, 0,
            )
            struct.pack_into("<IIQQ", buf, 32, 0x80000028, 24, 64, 0)
            return bytes(buf) + tag

        def _fake_links(platform_name: str) -> dict[str, Any]:
            if platform_name == "windows-x86_64":
                return {
                    "crt_mode": "msvc-static-libcmt (/MT)",
                    "dynamic_linker_check": "pe-imports+msvc-defaultlib",
                    "dynamic_imports": ["KERNEL32.dll"],
                    "rpaths": [],
                    "unresolved_dynamic_imports": [],
                    "unexpected_dynamic_imports": [],
                    "tinycc_dynamic_dependency": False,
                    "msvc_defaultlibs": {
                        "io_native.obj": ["LIBCMT"],
                        "__moonbit_link_core__/cuesmith.obj": ["LIBCMT"],
                    },
                }
            if platform_name == "macos-arm64":
                crt = "system-dynamic-libSystem"
                linker_check = "otool-L+otool-l"
                imports = ["/usr/lib/libSystem.B.dylib"]
            else:
                crt = "system-dynamic-libc"
                linker_check = "readelf+ldd"
                imports = ["libc.so.6"]

            return {
                "crt_mode": crt,
                "dynamic_linker_check": linker_check,
                "dynamic_imports": imports,
                "rpaths": [],
                "unresolved_dynamic_imports": [],
                "unexpected_dynamic_imports": [],
                "tinycc_dynamic_dependency": False,
                "msvc_defaultlibs": {},
            }

        def _write_fake_bin_and_manifest(
            path: Path, raw: bytes, plat_name: str, fmt: str, git_sha: str = commit, ver: str = "0.1.0"
        ) -> Path:
            path.write_bytes(raw)
            mpath = Path(f"{path}.build-manifest.json")
            mpath.write_text(
                json.dumps(
                    {
                        "schema_version": 1,
                        "version": ver,
                        "git_commit": git_sha,
                        "git_dirty": False,
                        "mode": "release",
                        "target": "native",
                        "platform": plat_name,
                        "binary_name": path.name,
                        "binary_sha256": sha256_bytes(raw),
                        "binary_size": len(raw),
                        "binary_format": fmt,
                        "moon_version_all": [f"moonc {PINNED_MOONBIT_VERSION}"],
                        "moon_core_notice_sha256": REQUIRED_LICENSE_SHA256[
                            "LICENSES/MoonBit-Core-NOTICE.txt"
                        ],
                        "build_command": [
                            "moon", "build", "--target", "native", "--release", "cmd/cuesmith"
                        ],
                        "c_compiler": "test-cc",
                        "link_inputs": _fake_links(plat_name),
                        "built_at_utc": "2026-12-12T00:00:00Z",
                    },
                    indent=2,
                ),
                encoding="utf-8",
            )
            return mpath

        win_bin = bins_dir / "cuesmith.exe"
        _write_fake_bin_and_manifest(win_bin, _make_fake_pe_x64(b"WIN-CLI"), "windows-x86_64", "pe-x86_64")
        lin_bin = bins_dir / "cuesmith-linux"
        _write_fake_bin_and_manifest(lin_bin, _make_fake_elf(62, b"LIN-CLI"), "linux-x86_64", "elf-x86_64")
        arm_bin = bins_dir / "cuesmith-arm64"
        _write_fake_bin_and_manifest(arm_bin, _make_fake_elf(183, b"ARM-CLI"), "linux-arm64", "elf-arm64")
        mac_bin = bins_dir / "cuesmith-macos"
        _write_fake_bin_and_manifest(mac_bin, _make_fake_macho_arm64(b"MAC-CLI"), "macos-arm64", "macho-arm64")

        # 0. Provenance negative tests: stale commit, tampered SHA, wrong arch, and non-binary LICENSE
        stale_bin = bins_dir / "stale.exe"
        _write_fake_bin_and_manifest(
            stale_bin, _make_fake_pe_x64(b"STALE"), "windows-x86_64", "pe-x86_64", git_sha="1111" * 10
        )
        stale_err = _expect_exit(
            package_release,
            root=fake_root,
            out_dir=tmp / "out_stale",
            plat="windows-x86_64",
            binary_path=stale_bin,
            commit_override=commit,
        )
        assert "git_commit" in stale_err, stale_err

        tampered_bin = bins_dir / "tampered.exe"
        _write_fake_bin_and_manifest(
            tampered_bin, _make_fake_pe_x64(b"ORIG"), "windows-x86_64", "pe-x86_64"
        )
        tampered_bin.write_bytes(_make_fake_pe_x64(b"MODIFIED"))
        tampered_err = _expect_exit(
            package_release,
            root=fake_root,
            out_dir=tmp / "out_tampered",
            plat="windows-x86_64",
            binary_path=tampered_bin,
            commit_override=commit,
        )
        assert "SHA-256 mismatch" in tampered_err, tampered_err

        wrong_arch_err = _expect_exit(
            package_release,
            root=fake_root,
            out_dir=tmp / "out_wrong_arch",
            plat="windows-x86_64",
            binary_path=lin_bin,
            commit_override=commit,
        )
        assert "MZ header" in wrong_arch_err, wrong_arch_err

        for key, bad_value, expected in (
            ("mode", "debug", "release build"),
            ("target", "js", "release build"),
            ("git_dirty", True, "dirty build"),
            (
                "moon_version_all",
                [
                    "moonc 0.0.0",
                    f"other {PINNED_MOONBIT_VERSION}",
                ],
                "toolchain",
            ),
            ("moon_core_notice_sha256", "0" * 64, "Core NOTICE"),
            ("binary_size", 1, "binary_size"),
            ("link_inputs", {}, "dynamic_imports"),
        ):
            bad_bin = bins_dir / f"invalid_{key}.exe"
            marker = _write_fake_bin_and_manifest(
                bad_bin,
                _make_fake_pe_x64(b"BAD-META"),
                "windows-x86_64",
                "pe-x86_64",
            )
            record = _load_json_file(marker)
            record[key] = bad_value
            marker.write_text(json.dumps(record), encoding="utf-8")

            message = _expect_exit(
                package_release,
                root=fake_root,
                out_dir=tmp / f"bad_{key}",
                plat="windows-x86_64",
                binary_path=bad_bin,
                commit_override=commit,
            )
            assert expected in message, (key, message)

        _expect_exit(
            inspect_native_binary_header,
            b"\xca\xfe\xba\xbe" + bytes(28),
            "macos-arm64",
        )
        _expect_exit(
            inspect_native_binary_header,
            b"\x7fELF\x02\x01" + bytes(12) + b"\x3e\x00",
            "linux-x86_64",
        )

        license_as_exe = bins_dir / "not_exe.exe"
        _write_fake_bin_and_manifest(
            license_as_exe,
            load_validated_license_bytes("LICENSE", root=repo_root()),
            "windows-x86_64",
            "pe-x86_64",
        )
        license_err = _expect_exit(
            package_release,
            root=fake_root,
            out_dir=tmp / "out_lic_exe",
            plat="windows-x86_64",
            binary_path=license_as_exe,
            commit_override=commit,
        )
        assert "MZ header" in license_err, license_err

        # 1. Determinism check for .zip and .tar.gz
        out_a = tmp / "out_a"
        out_b = tmp / "out_b"
        res_win_a = package_release(
            root=fake_root,
            out_dir=out_a,
            plat="windows-x86_64",
            binary_path=win_bin,
            commit_override=commit,
        )
        res_win_b = package_release(
            root=fake_root,
            out_dir=out_b,
            plat="windows-x86_64",
            binary_path=win_bin,
            commit_override=commit,
        )
        assert res_win_a["meta"]["sha256"] == res_win_b["meta"]["sha256"], (
            "windows .zip archive must be deterministic"
        )
        verify_release_dir(out_a, root=fake_root, commit_override=commit)

        out_lin_a = tmp / "out_lin_a"
        out_lin_b = tmp / "out_lin_b"
        res_lin_a = package_release(
            root=fake_root,
            out_dir=out_lin_a,
            plat="linux-x86_64",
            binary_path=lin_bin,
            commit_override=commit,
        )
        res_lin_b = package_release(
            root=fake_root,
            out_dir=out_lin_b,
            plat="linux-x86_64",
            binary_path=lin_bin,
            commit_override=commit,
        )
        assert res_lin_a["meta"]["sha256"] == res_lin_b["meta"]["sha256"], (
            "linux .tar.gz archive must be deterministic"
        )
        verify_release_dir(out_lin_a, root=fake_root, commit_override=commit)

        # 2. Multi-platform merge + web-ide archive + verify pass
        merged_dir = tmp / "merged"
        merged_dir.mkdir()
        for plat_name, bin_p in (
            ("windows-x86_64", win_bin),
            ("linux-x86_64", lin_bin),
            ("linux-arm64", arm_bin),
            ("macos-arm64", mac_bin),
        ):
            stage = tmp / f"stage_{plat_name}"
            package_release(
                root=fake_root,
                out_dir=stage,
                plat=plat_name,
                binary_path=bin_p,
                commit_override=commit,
            )
            for item in stage.iterdir():
                if item.name != "SHA256SUMS":
                    shutil.copy2(item, merged_dir / item.name)

        apache_bytes = load_validated_license_bytes("LICENSE", root=repo_root())
        notice_bytes = _synthetic_notice_bytes()
        web_payloads: dict[str, bytes] = {
            "LICENSE": apache_bytes,
            "NOTICE": notice_bytes,
            **{
                rel_lic: load_validated_license_bytes(rel_lic, root=repo_root())
                for rel_lic, _, _ in sorted(REQUIRED_LICENSE_FILES)
            },
            "app.js": b"// app\n",
            "cuesmith-studio.js": b"// studio\n",
            "index.html": b"<!doctype html>\n",
            "styles.css": b"body{}\n",
            "worker.js": b"// worker\n",
        }
        web_manifest_bytes = (
            json.dumps(
                {
                    "schema_version": 1,
                    "version": "0.1.0",
                    "git_commit": commit,
                    "git_dirty": False,
                    "moon_version_all": [f"moonc {PINNED_MOONBIT_VERSION}"],
                    "moon_core_notice_sha256": REQUIRED_LICENSE_SHA256[
                        "LICENSES/MoonBit-Core-NOTICE.txt"
                    ],
                    "build_command": [
                        "moon", "build", "--target", "js", "--release", "cmd/studio"
                    ],
                    "mode": "release",
                    "target": "js",
                    "files": {
                        k: {"sha256": sha256_bytes(v), "bytes": len(v)}
                        for k, v in web_payloads.items()
                    },
                },
                indent=2,
                sort_keys=True,
            )
            + "\n"
        ).encode("utf-8")
        web_entries: list[tuple[str, bytes | None, int]] = [
            ("cuesmith-v0.1.0-web-ide/", None, 0o755),
            ("cuesmith-v0.1.0-web-ide/LICENSES/", None, 0o755),
            *(
                (f"cuesmith-v0.1.0-web-ide/{k}", v, 0o644)
                for k, v in sorted(web_payloads.items())
            ),
            ("cuesmith-v0.1.0-web-ide/build-manifest.json", web_manifest_bytes, 0o644),
        ]
        web_tar_bytes = build_deterministic_targz_bytes(web_entries)
        web_arc_name = "cuesmith-v0.1.0-web-ide.tar.gz"
        (merged_dir / web_arc_name).write_bytes(web_tar_bytes)
        (merged_dir / "SHA256SUMS-web-ide").write_text(
            format_sha256sums([(sha256_bytes(web_tar_bytes), web_arc_name)]),
            encoding="utf-8",
            newline="\n",
        )

        merge_res = merge_release_dir(merged_dir, root=fake_root)
        assert len(merge_res["platforms"]) == 4
        assert len(merge_res["archives"]) == 5
        verify_res = verify_release_dir(merged_dir, root=fake_root)
        assert len(verify_res["verified_archives"]) == 5

        # 3. Tampered archive detection
        tamper_dir = tmp / "tamper_archive"
        shutil.copytree(out_lin_a, tamper_dir)
        arc_file = tamper_dir / "cuesmith-v0.1.0-linux-x86_64.tar.gz"
        raw_arc = bytearray(arc_file.read_bytes())
        raw_arc[-1] ^= 0xFF
        arc_file.write_bytes(bytes(raw_arc))
        _expect_exit(verify_release_dir, tamper_dir, root=fake_root)

        # 4. Bad checksum in SHA256SUMS detection
        bad_sum_dir = tmp / "bad_checksum"
        shutil.copytree(out_a, bad_sum_dir)
        (bad_sum_dir / "SHA256SUMS").write_text(
            f"{'0' * 64}  cuesmith-v0.1.0-windows-x86_64.zip\n", encoding="utf-8"
        )
        _expect_exit(verify_release_dir, bad_sum_dir, root=fake_root)

        # 5. Single-fault missing/truncated legal file detection in CLI & Web IDE archives
        valid_cli_zip = Path(res_win_a["archive"])
        cli_root = "cuesmith-v0.1.0-windows-x86_64"
        with zipfile.ZipFile(valid_cli_zip, "r") as zf:
            baseline_cli_entries = [
                (
                    info.filename,
                    None if info.is_dir() else zf.read(info.filename),
                    0o755 if info.is_dir() or info.filename.endswith(".exe") else 0o644,
                )
                for info in zf.infolist()
            ]
        truncated_unicode_bytes = (
            "UNICODE LICENSE V3\n\nCOPYRIGHT AND PERMISSION NOTICE\n\n"
            "Except as contained in this notice, authorization of the copyright holder.\n"
        ).encode("utf-8")

        def _check_single_fault_zip(
            fault_entries: list[tuple[str, bytes | None, int]],
            expected_substr: str,
            label: str,
        ) -> None:
            fault_dir = tmp / f"fault_{label}"
            fault_dir.mkdir()
            arc_bytes = build_deterministic_zip_bytes(fault_entries)
            arc_name = "cuesmith-v0.1.0-windows-x86_64.zip"
            (fault_dir / arc_name).write_bytes(arc_bytes)
            (fault_dir / "SHA256SUMS").write_text(
                format_sha256sums([(sha256_bytes(arc_bytes), arc_name)]),
                encoding="utf-8",
                newline="\n",
            )
            err = _expect_exit(verify_release_dir, fault_dir, root=fake_root)
            assert expected_substr in err, f"{label}: expected {expected_substr!r} in {err!r}"

        _check_single_fault_zip(
            [
                *baseline_cli_entries,
                (f"{cli_root}/unexpected.txt", None, 0o755),
            ],
            "inconsistent entry type",
            "zip_directory_mode_without_slash",
        )

        _check_single_fault_zip(
            [
                *baseline_cli_entries,
                (f"{cli_root}/unexpected/", None, 0o755),
            ],
            "unexpected directories",
            "zip_unexpected_directory",
        )

        _check_single_fault_zip(
            [
                *baseline_cli_entries,
                (f"{cli_root}/unexpected/", b"payload", 0o644),
            ],
            "inconsistent entry type",
            "zip_regular_mode_with_slash",
        )

        two_line_apache_bytes = b"Apache License\nVersion 2.0\n"
        unicode_only_notice_bytes = load_validated_license_bytes(
            "LICENSES/Unicode-3.0.txt", root=repo_root()
        )
        # Single-line symbol scope omission in NOTICE (even when all license texts remain)
        missing_symbol_notice_bytes = notice_bytes.replace(
            b"DRAFT2020_12_META_FORMAT_ASSERTION_JSON", b"OMITTED_SYMBOL"
        )
        _check_single_fault_zip(
            [
                (e[0], missing_symbol_notice_bytes, e[2])
                if e[0] == f"{cli_root}/NOTICE"
                else e
                for e in baseline_cli_entries
            ],
            "DRAFT2020_12_META_FORMAT_ASSERTION_JSON",
            "cli_notice_missing_single_symbol",
        )
        for rel_lic, _, _ in REQUIRED_LICENSE_FILES:
            _check_single_fault_zip(
                [e for e in baseline_cli_entries if e[0] != f"{cli_root}/{rel_lic}"],
                rel_lic,
                f"cli_missing_{Path(rel_lic).stem}",
            )
        _check_single_fault_zip(
            [
                (e[0], two_line_apache_bytes, e[2])
                if e[0] == f"{cli_root}/LICENSE"
                else e
                for e in baseline_cli_entries
            ],
            "LICENSE",
            "cli_stub_apache_license",
        )
        _check_single_fault_zip(
            [
                (e[0], unicode_only_notice_bytes, e[2])
                if e[0] == f"{cli_root}/NOTICE"
                else e
                for e in baseline_cli_entries
            ],
            "NOTICE",
            "cli_notice_missing_attribution",
        )
        _check_single_fault_zip(
            [e for e in baseline_cli_entries if e[0] != f"{cli_root}/NOTICE"],
            "NOTICE",
            "cli_missing_notice",
        )
        _check_single_fault_zip(
            [e for e in baseline_cli_entries if e[0] != f"{cli_root}/LICENSES/Unicode-3.0.txt"],
            "LICENSES/Unicode-3.0.txt",
            "cli_missing_unicode",
        )
        _check_single_fault_zip(
            [e for e in baseline_cli_entries if e[0] != f"{cli_root}/LICENSES/WHATWG-BSD-3-Clause.txt"],
            "LICENSES/WHATWG-BSD-3-Clause.txt",
            "cli_missing_whatwg",
        )
        _check_single_fault_zip(
            [e for e in baseline_cli_entries if e[0] != f"{cli_root}/LICENSES/JSON-Schema-BSD-3-Clause.txt"],
            "LICENSES/JSON-Schema-BSD-3-Clause.txt",
            "cli_missing_json_schema_lic",
        )
        _check_single_fault_zip(
            [
                (e[0], truncated_unicode_bytes, e[2])
                if e[0] == f"{cli_root}/LICENSES/Unicode-3.0.txt"
                else e
                for e in baseline_cli_entries
            ],
            "LICENSES/Unicode-3.0.txt",
            "cli_truncated_unicode",
        )
        _check_single_fault_zip(
            [
                (e[0], b"CueSmith\n" + truncated_unicode_bytes, e[2])
                if e[0] == f"{cli_root}/NOTICE"
                else e
                for e in baseline_cli_entries
            ],
            "NOTICE",
            "cli_truncated_notice",
        )

        # Valid archive verified against a repo root missing NOTICE must fail closed
        no_notice_repo = tmp / "no_notice_repo"
        shutil.copytree(fake_root, no_notice_repo)
        (no_notice_repo / "NOTICE").unlink()
        missing_repo_notice_err = _expect_exit(
            verify_release_dir, out_a, root=no_notice_repo
        )
        assert "NOTICE" in missing_repo_notice_err, (
            f"expected NOTICE error when repo NOTICE missing, got: {missing_repo_notice_err!r}"
        )

        def _check_single_fault_web(
            fault_entries: list[tuple[str, bytes | None, int]],
            expected_substr: str,
            label: str,
        ) -> None:
            fault_dir = tmp / f"fault_web_{label}"
            fault_dir.mkdir()
            arc_bytes = build_deterministic_targz_bytes(fault_entries)
            (fault_dir / web_arc_name).write_bytes(arc_bytes)
            (fault_dir / "SHA256SUMS").write_text(
                format_sha256sums([(sha256_bytes(arc_bytes), web_arc_name)]),
                encoding="utf-8",
                newline="\n",
            )
            err = _expect_exit(verify_release_dir, fault_dir, root=fake_root)
            assert expected_substr in err, f"{label}: expected {expected_substr!r} in {err!r}"

        _check_single_fault_web(
            [
                (e[0], two_line_apache_bytes, e[2])
                if e[0] == "cuesmith-v0.1.0-web-ide/LICENSE"
                else e
                for e in web_entries
            ],
            "LICENSE",
            "stub_apache_license",
        )
        _check_single_fault_web(
            [
                (e[0], unicode_only_notice_bytes, e[2])
                if e[0] == "cuesmith-v0.1.0-web-ide/NOTICE"
                else e
                for e in web_entries
            ],
            "NOTICE",
            "notice_missing_attribution",
        )
        _check_single_fault_web(
            [e for e in web_entries if e[0] != "cuesmith-v0.1.0-web-ide/NOTICE"],
            "NOTICE",
            "missing_notice",
        )
        _check_single_fault_web(
            [
                (e[0], b"// tampered studio\n", e[2])
                if e[0] == "cuesmith-v0.1.0-web-ide/cuesmith-studio.js"
                else e
                for e in web_entries
            ],
            "cuesmith-studio.js",
            "tampered_studio_js",
        )
        _check_single_fault_web(
            [
                (e[0], truncated_unicode_bytes, e[2])
                if e[0] == "cuesmith-v0.1.0-web-ide/LICENSES/Unicode-3.0.txt"
                else e
                for e in web_entries
            ],
            "LICENSES/Unicode-3.0.txt",
            "truncated_unicode",
        )

        # 6. Unsafe archive entries (.., /abs, symlink) detection for .zip and .tar.gz
        unsafe_zip = tmp / "unsafe.zip"
        with zipfile.ZipFile(unsafe_zip, "w") as zf:
            zi = zipfile.ZipInfo("cuesmith-v0.1.0-windows-x86_64/../evil.txt")
            zi.external_attr = (stat.S_IFREG | 0o644) << 16
            zf.writestr(zi, b"bad")
        _expect_exit(_inspect_zip_archive, unsafe_zip)

        sym_zip = tmp / "symlink.zip"
        with zipfile.ZipFile(sym_zip, "w") as zf:
            zi = zipfile.ZipInfo("cuesmith-v0.1.0-windows-x86_64/link")
            zi.create_system = 3
            zi.external_attr = (stat.S_IFLNK | 0o777) << 16
            zf.writestr(zi, b"/etc/passwd")
        _expect_exit(_inspect_zip_archive, sym_zip)

        unsafe_tar = tmp / "unsafe.tar.gz"
        with tarfile.open(unsafe_tar, "w:gz") as tf:
            ti = tarfile.TarInfo("/abs/evil")
            ti.size = 3
            tf.addfile(ti, io.BytesIO(b"bad"))
        _expect_exit(_inspect_targz_archive, unsafe_tar)

        sym_tar = tmp / "symlink.tar.gz"
        with tarfile.open(sym_tar, "w:gz") as tf:
            ti = tarfile.TarInfo("cuesmith-v0.1.0-linux-x86_64/link")
            ti.type = tarfile.SYMTYPE
            ti.linkname = "/etc/passwd"
            tf.addfile(ti)
        _expect_exit(_inspect_targz_archive, sym_tar)

        # 7. Commit mismatch across platforms rejected by --merge-dir
        mismatch_dir = tmp / "commit_mismatch"
        shutil.copytree(merged_dir, mismatch_dir)
        mac_info_path = mismatch_dir / "build-info-macos-arm64.json"
        mac_info = json.loads(mac_info_path.read_text(encoding="utf-8"))
        mac_info["commit"] = "deadbeef" * 5
        mac_info_path.write_text(json.dumps(mac_info, indent=2), encoding="utf-8")
        _expect_exit(merge_release_dir, mismatch_dir, root=fake_root)

        # 7b. Web IDE commit mismatch rejected by both --merge-dir and --verify-dir
        web_mismatch_dir = tmp / "web_commit_mismatch"
        shutil.copytree(merged_dir, web_mismatch_dir)
        stale_manifest_entry = next(
            e[1] for e in web_entries if e[0] == "cuesmith-v0.1.0-web-ide/build-manifest.json"
        )
        assert stale_manifest_entry is not None
        stale_manifest = json.loads(stale_manifest_entry.decode("utf-8"))
        stale_manifest["git_commit"] = "cafebabe" * 5
        stale_manifest_bytes = (json.dumps(stale_manifest, indent=2, sort_keys=True) + "\n").encode("utf-8")
        stale_web_entries = [
            (e[0], stale_manifest_bytes, e[2])
            if e[0] == "cuesmith-v0.1.0-web-ide/build-manifest.json"
            else e
            for e in web_entries
        ]
        stale_web_bytes = build_deterministic_targz_bytes(stale_web_entries)
        (web_mismatch_dir / web_arc_name).write_bytes(stale_web_bytes)
        (web_mismatch_dir / "SHA256SUMS-web-ide").write_text(
            format_sha256sums([(sha256_bytes(stale_web_bytes), web_arc_name)]),
            encoding="utf-8",
            newline="\n",
        )
        merge_web_err = _expect_exit(merge_release_dir, web_mismatch_dir, root=fake_root)
        assert "inconsistent commits" in merge_web_err, f"unexpected merge err: {merge_web_err!r}"
        # Also verify verify_release_dir rejects stale Web IDE commit even when SHA256SUMS/build-info.json match disk
        stale_sum_entries = [
            (sha256_bytes(stale_web_bytes), web_arc_name) if n == web_arc_name else (d, n)
            for d, n in parse_sha256sums(web_mismatch_dir / "SHA256SUMS")
        ]
        (web_mismatch_dir / "SHA256SUMS").write_text(
            format_sha256sums(stale_sum_entries), encoding="utf-8", newline="\n"
        )
        merged_json = json.loads((web_mismatch_dir / "build-info.json").read_text(encoding="utf-8"))
        merged_json["archives"][web_arc_name] = {
            "sha256": sha256_bytes(stale_web_bytes),
            "bytes": len(stale_web_bytes),
        }
        (web_mismatch_dir / "build-info.json").write_text(
            json.dumps(merged_json, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )
        verify_web_err = _expect_exit(verify_release_dir, web_mismatch_dir, root=fake_root)
        assert "inconsistent commit" in verify_web_err, f"unexpected verify err: {verify_web_err!r}"

        # 7c. Metadata-only merged build-info.json without per-platform build-info-*.json
        metadata_only = tmp / "merged_metadata_only"
        shutil.copytree(merged_dir, metadata_only)
        for platform_name in SUPPORTED_PLATFORMS:
            (metadata_only / f"build-info-{platform_name}.json").unlink()

        verify_release_dir(metadata_only, root=fake_root, commit_override=commit)

        unexpected_asset = metadata_only / "cuesmith-v0.1.0-extra.exe"
        unexpected_asset.write_bytes(b"unexpected release asset")

        unexpected_error = _expect_exit(
            verify_release_dir,
            metadata_only,
            root=fake_root,
            commit_override=commit,
        )
        assert "unexpected release asset" in unexpected_error, unexpected_error

        unexpected_asset.unlink()

        missing_web_merged = tmp / "merged_missing_web"
        shutil.copytree(metadata_only, missing_web_merged)
        (missing_web_merged / web_arc_name).unlink()
        sum_web_arc = missing_web_merged / "SHA256SUMS-web-ide"
        if sum_web_arc.exists():
            sum_web_arc.unlink()
        kept_sums = [
            (d, n)
            for d, n in parse_sha256sums(missing_web_merged / "SHA256SUMS")
            if n != web_arc_name
        ]
        (missing_web_merged / "SHA256SUMS").write_text(
            format_sha256sums(kept_sums),
            encoding="utf-8",
            newline="\n",
        )
        missing_web_info = _load_json_file(missing_web_merged / "build-info.json")
        missing_web_info["archives"].pop(web_arc_name, None)
        (missing_web_merged / "build-info.json").write_text(
            json.dumps(missing_web_info, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        missing_web_err = _expect_exit(
            verify_release_dir,
            missing_web_merged,
            root=fake_root,
            commit_override=commit,
        )
        assert "four CLI archives and one Web IDE archive" in missing_web_err, missing_web_err

        merged_path = metadata_only / "build-info.json"
        record = _load_json_file(merged_path)
        record["platforms"]["windows-x86_64"]["binary_sha256"] = "0" * 64
        merged_path.write_text(json.dumps(record), encoding="utf-8")

        meta_err = _expect_exit(
            verify_release_dir,
            metadata_only,
            root=fake_root,
            commit_override=commit,
        )
        assert "binary metadata mismatch" in meta_err, meta_err

        # 8. Symlink out-dir rejection
        outside = tmp / "outside_dir"
        outside.mkdir()
        sym_out = tmp / "sym_out"
        try:
            os.symlink(outside, sym_out, target_is_directory=True)
        except OSError as exc:
            if os.name == "nt" and getattr(exc, "winerror", None) == 1314:
                sym_out = None
            else:
                raise
        if sym_out is not None:
            _expect_exit(validate_dir_path, sym_out)

        # 9. Hardened _validate_link_inputs negative tests (Linux & macOS rpaths/non-system/unresolved)
        for plat_name, mutate_link, expected_substr in (
            (
                "linux-x86_64",
                lambda li: li.__setitem__("rpaths", ["/home/runner/lib"]),
                "rpaths",
            ),
            (
                "linux-x86_64",
                lambda li: li.__setitem__("unresolved_dynamic_imports", ["libfoo.so.1"]),
                "unresolved_dynamic_imports",
            ),
            (
                "linux-x86_64",
                lambda li: li.__setitem__("unexpected_dynamic_imports", ["libfoo.so.1"]),
                "unexpected_dynamic_imports",
            ),
            (
                "linux-x86_64",
                lambda li: li.__setitem__("dynamic_imports", ["libc.so.6", "libfoo.so.1"]),
                "unexpected non-system Linux imports",
            ),
            (
                "linux-x86_64",
                lambda li: li.__setitem__("dynamic_linker_check", "readelf-only"),
                "readelf+ldd",
            ),
            (
                "macos-arm64",
                lambda li: li.__setitem__("rpaths", ["/opt/homebrew/lib"]),
                "rpaths",
            ),
            (
                "macos-arm64",
                lambda li: li.__setitem__(
                    "dynamic_imports",
                    ["/opt/homebrew/lib/libfoo.dylib", "/usr/lib/libSystem.B.dylib"],
                ),
                "unexpected non-system macOS imports",
            ),
            (
                "macos-arm64",
                lambda li: li.__setitem__(
                    "dynamic_imports",
                    ["/usr/lib/libSystem.B.dylib", "@rpath/libbar.dylib"],
                ),
                "unexpected non-system macOS imports",
            ),
            (
                "macos-arm64",
                lambda li: li.__setitem__("dynamic_linker_check", "otool-L-only"),
                "otool-L+otool-l",
            ),
            (
                "windows-x86_64",
                lambda li: li.__setitem__(
                    "dynamic_imports",
                    ["KERNEL32.dll", "api-ms-win-crt-runtime-l1-1-0.dll"],
                ),
                "dynamic CRT conflicts with /MT",
            ),
            (
                "windows-x86_64",
                lambda li: li.__setitem__(
                    "dynamic_imports",
                    ["KERNEL32.dll", "api-ms-win-crt-stdio-l1-1-0.dll"],
                ),
                "dynamic CRT conflicts with /MT",
            ),
        ):
            bad_rec = {
                "platform": plat_name,
                "c_compiler": "test-cc",
                "link_inputs": _fake_links(plat_name),
            }
            mutate_link(bad_rec["link_inputs"])
            err = _expect_exit(_validate_link_inputs, bad_rec, f"test_{plat_name}")
            assert expected_substr in err, f"expected {expected_substr!r} in {err!r}"

        # Non-CRT Windows API Set system DLL remains permitted
        ok_win_apiset = {
            "platform": "windows-x86_64",
            "c_compiler": "test-cc",
            "link_inputs": _fake_links("windows-x86_64"),
        }
        ok_win_apiset["link_inputs"]["dynamic_imports"] = [
            "KERNEL32.dll",
            "api-ms-win-core-synch-l1-2-0.dll",
        ]
        _validate_link_inputs(ok_win_apiset, "test_windows_apiset_ok")

        # 10. Isolated smoke environment strips MoonBit/build/linker variables
        smoke_env_dir = tmp / "smoke_env_check"
        smoke_env_dir.mkdir()
        import unittest.mock

        with unittest.mock.patch.dict(
            os.environ,
            {
                "MOON_HOME": "/fake/.moon",
                "LD_LIBRARY_PATH": "/fake/lib",
                "DYLD_LIBRARY_PATH": "/fake/dylib",
                "CUESMITH_BIN": "/fake/cuesmith",
                "PATH": "/fake/.moon/bin:/fake/_build/bin:/usr/bin",
            },
            clear=False,
        ):
            clean_env = _build_isolated_smoke_env(smoke_env_dir)
        for forbidden_key in ("MOON_HOME", "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "CUESMITH_BIN"):
            assert forbidden_key not in clean_env, f"{forbidden_key} leaked into smoke env"
        assert ".moon" not in clean_env.get("PATH", ""), clean_env
        assert "_build" not in clean_env.get("PATH", ""), clean_env

        # 11. Extracted CLI archive smoke tests (cross-platform block, SHA mismatch, bad mode, mocked pass/fail)
        host_plat = detect_host_platform()
        other_plat = "macos-arm64" if host_plat != "macos-arm64" else "linux-x86_64"
        other_arc = merged_dir / archive_name_for("0.1.0", other_plat)
        cross_err = _expect_exit(
            smoke_extracted_cli_archive,
            other_arc,
            expected_version="0.1.0",
            expected_notice_bytes=notice_bytes,
        )
        assert "non-host CLI archive" in cross_err, cross_err

        host_arc = merged_dir / archive_name_for("0.1.0", host_plat)
        sha_err = _expect_exit(
            smoke_extracted_cli_archive,
            host_arc,
            expected_version="0.1.0",
            expected_notice_bytes=notice_bytes,
            expected_sha256="0" * 64,
        )
        assert "SHA-256 mismatch" in sha_err, sha_err

        # Non-executable Unix binary mode in tar.gz rejected (never masked with chmod)
        bad_mode_lin = tmp / "cuesmith-v0.1.0-linux-x86_64.tar.gz"
        with tarfile.open(merged_dir / "cuesmith-v0.1.0-linux-x86_64.tar.gz", "r:gz") as tf_in:
            bad_mode_entries: list[tuple[str, bytes | None, int]] = []
            for m in tf_in.getmembers():
                if m.isdir():
                    bad_mode_entries.append((m.name + "/", None, 0o755))
                else:
                    fp = tf_in.extractfile(m)
                    assert fp is not None
                    mode_val = 0o644
                    bad_mode_entries.append((m.name, fp.read(), mode_val))
        bad_mode_lin.write_bytes(build_deterministic_targz_bytes(bad_mode_entries))
        bad_mode_err = _expect_exit(
            verify_archive_safety_and_layout,
            bad_mode_lin,
            expected_version="0.1.0",
            expected_notice_bytes=notice_bytes,
        )
        assert "expected 0o755" in bad_mode_err, bad_mode_err

        def _make_mock_cli_subprocess(fault: str | None = None):
            def _fake_run(argv, **kwargs):
                sub = argv[1]
                stdin_b = kwargs.get("input") or b""
                if sub == "version":
                    out = b"cuesmith 9.9.9\n" if fault == "bad_version" else b"cuesmith 0.1.0\n"
                    return subprocess.CompletedProcess(argv, 0, out, b"")
                if sub == "eval":
                    if b"invalid" in stdin_b:
                        rc = 0 if fault == "invalid_passes" else 1
                        return subprocess.CompletedProcess(argv, rc, b"", b"parse error\n")
                    rc = 1 if fault == "eval_fails" else 0
                    return subprocess.CompletedProcess(argv, rc, b"a: 1\nb: 3\n", b"")
                if sub == "export":
                    return subprocess.CompletedProcess(argv, 0, b'{"a":1,"b":3}\n', b"")
                if sub == "vet":
                    if "invalid.json" in argv:
                        rc = 0 if fault == "vet_invalid_passes" else 1
                        return subprocess.CompletedProcess(argv, rc, b"", b"port: invalid\n")
                    return subprocess.CompletedProcess(argv, 0, b"", b"")
                if sub == "fmt":
                    return subprocess.CompletedProcess(argv, 0, b"x: 1 + 2\n", b"")
                if sub == "lsp":
                    lsp_ver = "9.9.9" if fault == "bad_lsp_version" else "0.1.0"
                    init_obj: dict[str, Any] = {
                        "jsonrpc": "2.0",
                        "id": 1,
                        "result": {
                            "capabilities": {"hoverProvider": True},
                            "serverInfo": {"name": "cuesmith-lsp", "version": lsp_ver},
                        },
                    }
                    if fault == "init_has_error":
                        init_obj["error"] = {"code": -32603, "message": "boom"}
                    if fault == "shutdown_missing_result":
                        shut_obj: dict[str, Any] = {"jsonrpc": "2.0", "id": 2}
                    elif fault == "shutdown_bad_result_type":
                        shut_obj = {"jsonrpc": "2.0", "id": 2, "result": {}}
                    else:
                        shut_obj = {"jsonrpc": "2.0", "id": 2, "result": None}
                    frames = _encode_lsp_frame(init_obj) + _encode_lsp_frame(shut_obj)
                    return subprocess.CompletedProcess(argv, 0, frames, b"")
                if sub == "diff-schema":
                    sarif_ver = "9.9.9" if fault == "bad_sarif_version" else "0.1.0"
                    sarif_payload = json.dumps(
                        {"runs": [{"tool": {"driver": {"name": "CueSmith", "version": sarif_ver}}}]}
                    ).encode("utf-8")
                    return subprocess.CompletedProcess(argv, 0, sarif_payload, b"")
                raise AssertionError(f"unexpected smoke subcommand: {argv}")
            return _fake_run

        with unittest.mock.patch.object(subprocess, "run", side_effect=_make_mock_cli_subprocess()):
            smoke_res = smoke_extracted_cli_archive(
                host_arc,
                expected_version="0.1.0",
                expected_notice_bytes=notice_bytes,
                expected_sha256=sha256_file(host_arc)[0],
            )
            assert smoke_res["platform"] == host_plat
            assert "lsp" in smoke_res["checks"] and "diff_schema_sarif" in smoke_res["checks"]

        for fault_name, expected_err in (
            ("bad_version", "`version` smoke failed"),
            ("eval_fails", "`eval -` smoke failed"),
            ("vet_invalid_passes", "`vet` negative smoke failed"),
            ("bad_lsp_version", "serverInfo mismatch"),
            ("init_has_error", "missing valid initialize result"),
            ("shutdown_missing_result", "shutdown failed"),
            ("shutdown_bad_result_type", "shutdown failed"),
            ("invalid_passes", "invalid-input smoke failed"),
            ("bad_sarif_version", "SARIF driver version mismatch"),
        ):
            with unittest.mock.patch.object(
                subprocess, "run", side_effect=_make_mock_cli_subprocess(fault_name)
            ):
                ferr = _expect_exit(
                    smoke_extracted_cli_archive,
                    host_arc,
                    expected_version="0.1.0",
                    expected_notice_bytes=notice_bytes,
                )
                assert expected_err in ferr, f"{fault_name}: expected {expected_err!r} in {ferr!r}"

        # 12. Extracted Web IDE archive smoke tests (pass, tampered asset, test_studio failure)
        web_arc_path = merged_dir / web_arc_name
        observed_bundle_dirs: list[str] = []

        def _fake_studio_run(argv, **kwargs):
            idx = argv.index("--bundle-dir")
            bdir = Path(argv[idx + 1])
            assert bdir.is_dir() and (bdir / "index.html").is_file()
            observed_bundle_dirs.append(str(bdir))
            return subprocess.CompletedProcess(argv, 0, "ALL STUDIO CHECKS PASSED\n", "")

        with unittest.mock.patch.object(subprocess, "run", side_effect=_fake_studio_run):
            web_smoke_res = smoke_extracted_web_ide_archive(
                web_arc_path,
                root=repo_root(),
                expected_version="0.1.0",
                expected_notice_bytes=notice_bytes,
                expected_sha256=sha256_file(web_arc_path)[0],
                expected_commit=commit,
            )
            assert web_smoke_res["test_studio_passed"] is True
            assert len(observed_bundle_dirs) == 1

        def _failing_studio_run(argv, **kwargs):
            return subprocess.CompletedProcess(argv, 1, "", "Node ESM failed\n")

        with unittest.mock.patch.object(subprocess, "run", side_effect=_failing_studio_run):
            wfail_err = _expect_exit(
                smoke_extracted_web_ide_archive,
                web_arc_path,
                root=repo_root(),
                expected_version="0.1.0",
                expected_notice_bytes=notice_bytes,
            )
            assert "test_studio.py failed" in wfail_err, wfail_err

        tampered_web_arc = tmp / web_arc_name
        tampered_web_entries = [
            (e[0], b"// tampered\n", e[2])
            if e[0] == "cuesmith-v0.1.0-web-ide/cuesmith-studio.js"
            else e
            for e in web_entries
        ]
        tampered_web_arc.write_bytes(build_deterministic_targz_bytes(tampered_web_entries))
        wtamp_err = _expect_exit(
            smoke_extracted_web_ide_archive,
            tampered_web_arc,
            root=repo_root(),
            expected_version="0.1.0",
            expected_notice_bytes=notice_bytes,
        )
        assert "cuesmith-studio.js" in wtamp_err, wtamp_err

        bad_mode_web_arc = tmp / f"badmode-{web_arc_name}"
        bad_mode_web_entries = [
            (e[0], e[1], 0o755)
            if e[0] == "cuesmith-v0.1.0-web-ide/app.js"
            else e
            for e in web_entries
        ]
        bad_mode_web_arc.write_bytes(build_deterministic_targz_bytes(bad_mode_web_entries))
        bad_mode_web_path = tmp / web_arc_name
        shutil.copy2(bad_mode_web_arc, bad_mode_web_path)
        wmode_err = _expect_exit(
            verify_archive_safety_and_layout,
            bad_mode_web_path,
            expected_version="0.1.0",
            expected_notice_bytes=notice_bytes,
        )
        assert "has mode 0o755, expected 0o644" in wmode_err, wmode_err

        bad_dir_web_entries = [
            (e[0], e[1], 0o777)
            if e[0] == "cuesmith-v0.1.0-web-ide/"
            else e
            for e in web_entries
        ]
        bad_mode_web_path.write_bytes(build_deterministic_targz_bytes(bad_dir_web_entries))
        wdir_mode_err = _expect_exit(
            verify_archive_safety_and_layout,
            bad_mode_web_path,
            expected_version="0.1.0",
            expected_notice_bytes=notice_bytes,
        )
        assert "has mode 0o777, expected 0o755" in wdir_mode_err, wdir_mode_err

        # 13. Invalid CLI smoke flag combinations fail closed
        assert "--smoke-cli requires --verify-dir" in _expect_exit(main, ["--smoke-cli"])
        assert "--smoke-cli cannot be combined" in _expect_exit(
            main, ["--merge-dir", str(merged_dir), "--verify-dir", str(merged_dir), "--smoke-cli"]
        )
        assert "--sha256sums requires" in _expect_exit(
            main, ["--sha256sums", str(merged_dir / "SHA256SUMS")]
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Package and verify deterministic CueSmith release archives."
    )
    parser.add_argument(
        "--platform",
        type=str,
        default=None,
        choices=SUPPORTED_PLATFORMS,
        help="Target release platform (auto-detected from host if omitted).",
    )
    parser.add_argument(
        "--binary",
        type=str,
        default=None,
        help="Path to pre-built cuesmith executable (builds via build_cli.py if omitted).",
    )
    parser.add_argument(
        "--build-manifest",
        type=str,
        default=None,
        help="Path to build-manifest.json produced by build_cli.py (defaults to <binary>.build-manifest.json).",
    )
    parser.add_argument(
        "--out-dir",
        type=str,
        default=None,
        help="Destination directory for packaged release archive and metadata (default: dist/).",
    )
    parser.add_argument(
        "--merge-dir",
        type=str,
        default=None,
        help="Merge per-platform build-info-*.json and archives into unified build-info.json & SHA256SUMS.",
    )
    parser.add_argument(
        "--verify-dir",
        type=str,
        default=None,
        help="Verify SHA256SUMS, build-info*.json, and archive safety/contents in directory.",
    )
    parser.add_argument(
        "--smoke-cli",
        action="store_true",
        help="When paired with --verify-dir, safely extract and smoke-test the host platform CLI archive.",
    )
    parser.add_argument(
        "--smoke-cli-archive",
        type=str,
        default=None,
        help="Safely extract and smoke-test a single host-platform CLI release archive in isolation.",
    )
    parser.add_argument(
        "--smoke-web-ide-archive",
        type=str,
        default=None,
        help="Safely extract and run scripts/test_studio.py against a Web IDE release archive.",
    )
    parser.add_argument(
        "--sha256sums",
        type=str,
        default=None,
        help="Optional SHA256SUMS file to verify before standalone --smoke-*-archive execution.",
    )
    parser.add_argument(
        "--version",
        type=str,
        default=None,
        help="Override expected version (defaults to moon.mod version).",
    )
    parser.add_argument(
        "--commit",
        type=str,
        default=None,
        help="Override git commit SHA (defaults to git rev-parse HEAD).",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Print structured JSON summary to stdout.",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run offline self-tests in a temporary directory.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        run_self_tests()
        print("PASS: package_release.py self-tests passed.")
        return 0

    root = repo_root()
    results: dict[str, Any] = {}

    if args.commit is not None and args.commit != detect_git_commit(root):
        raise SystemExit("--commit must match the current checkout")
    if args.version is not None and args.version != read_moon_mod_version(root):
        raise SystemExit("--version must match moon.mod")

    if args.smoke_cli and args.verify_dir is None:
        raise SystemExit("--smoke-cli requires --verify-dir")
    if args.smoke_cli and args.merge_dir is not None:
        raise SystemExit(
            "--smoke-cli cannot be combined with --merge-dir "
            "(merged releases span multiple architectures)"
        )
    if (
        args.sha256sums is not None
        and args.smoke_cli_archive is None
        and args.smoke_web_ide_archive is None
    ):
        raise SystemExit(
            "--sha256sums requires --smoke-cli-archive or --smoke-web-ide-archive"
        )

    if (
        args.merge_dir is not None
        or args.verify_dir is not None
        or args.smoke_cli_archive is not None
        or args.smoke_web_ide_archive is not None
    ):
        expected_ver = args.version or read_moon_mod_version(root)
        expected_commit = args.commit or detect_git_commit(root)
        expected_notice = _load_expected_notice_bytes(root)

        def _lookup_expected_sha(archive_path: Path) -> str | None:
            if args.sha256sums is None:
                return None
            entries = dict((fname, digest) for digest, fname in parse_sha256sums(Path(args.sha256sums)))
            if archive_path.name not in entries:
                raise SystemExit(
                    f"{args.sha256sums}: missing checksum entry for {archive_path.name!r}"
                )
            return entries[archive_path.name]

        if args.merge_dir is not None:
            results["merge"] = merge_release_dir(
                Path(args.merge_dir),
                root=root,
                version_override=args.version,
            )
            expected_archives = {
                archive_name_for(expected_ver, platform_name)
                for platform_name in SUPPORTED_PLATFORMS
            }
            expected_archives.add(f"cuesmith-v{expected_ver}-web-ide.tar.gz")
            if set(results["merge"]["archives"]) != expected_archives:
                raise SystemExit(
                    "release merge requires exactly four CLI archives and one Web IDE archive"
                )
            if set(results["merge"]["platforms"]) != set(SUPPORTED_PLATFORMS):
                raise SystemExit("release merge requires all four CLI platforms")
        if args.verify_dir is not None:
            vdir = Path(args.verify_dir)
            v_res = verify_release_dir(
                vdir,
                root=root,
                version_override=args.version,
                commit_override=expected_commit,
            )
            sum_map = v_res.pop("sha256_map", {})
            results["verify"] = v_res
            if args.smoke_cli:
                cli_arcs = [
                    arc
                    for arc in _list_release_archives(vdir)
                    if CLI_ARCHIVE_RE.match(arc.name)
                ]
                if len(cli_arcs) != 1:
                    raise SystemExit(
                        f"--smoke-cli with --verify-dir requires a single native CLI archive, "
                        f"found {[a.name for a in cli_arcs]}"
                    )
                results["smoke_cli"] = smoke_extracted_cli_archive(
                    cli_arcs[0],
                    expected_version=expected_ver,
                    expected_notice_bytes=expected_notice,
                    expected_sha256=sum_map.get(cli_arcs[0].name),
                )
        if args.smoke_cli_archive is not None:
            arc_p = Path(args.smoke_cli_archive)
            results["smoke_cli"] = smoke_extracted_cli_archive(
                arc_p,
                expected_version=expected_ver,
                expected_notice_bytes=expected_notice,
                expected_sha256=_lookup_expected_sha(arc_p),
            )
        if args.smoke_web_ide_archive is not None:
            arc_p = Path(args.smoke_web_ide_archive)
            results["smoke_web_ide"] = smoke_extracted_web_ide_archive(
                arc_p,
                root=root,
                expected_version=expected_ver,
                expected_notice_bytes=expected_notice,
                expected_sha256=_lookup_expected_sha(arc_p),
                expected_commit=expected_commit,
            )
        if args.as_json:
            print(json.dumps(results, indent=2, sort_keys=True))
        else:
            if "merge" in results:
                m = results["merge"]
                print(
                    f"MERGED {len(m['platforms'])} platforms, "
                    f"{len(m['archives'])} archives -> {m['sha256sums']}"
                )
            if "verify" in results:
                v = results["verify"]
                print(
                    f"VERIFIED {len(v['verified_archives'])} archives "
                    f"(version={v['version']}, commit={v['commit']})"
                )
            if "smoke_cli" in results:
                s = results["smoke_cli"]
                print(
                    f"SMOKED CLI {s['archive']} ({s['platform']}, "
                    f"{len(s['checks'])} checks passed)"
                )
            if "smoke_web_ide" in results:
                w = results["smoke_web_ide"]
                print(f"SMOKED WEB IDE {w['archive']} (commit={w['commit']})")
        return 0

    packaging_commit = args.commit or detect_git_commit(root)
    require_clean_packaging_checkout(root, packaging_commit)

    out_dir = Path(args.out_dir) if args.out_dir is not None else (root / "dist")
    bin_path = Path(args.binary) if args.binary is not None else None
    manifest_path = Path(args.build_manifest) if args.build_manifest is not None else None
    pkg_res = package_release(
        root=root,
        out_dir=out_dir,
        plat=args.platform,
        binary_path=bin_path,
        build_manifest_path=manifest_path,
        version_override=args.version,
        commit_override=packaging_commit,
        enforce_clean_checkout=True,
    )
    if args.as_json:
        print(json.dumps(pkg_res, indent=2, sort_keys=True))
    else:
        print(pkg_res["archive"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
