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
    "toolchain",
    "built_at_utc",
)

APACHE_LICENSE_SHA256 = (
    "560bf421eb92972125b70ae32f55774c583d656d699c1286c94723b8426983a0"
)
UNICODE_LICENSE_SHA256 = (
    "e7a93b009565cfce55919a381437ac4db883e9da2126fa28b91d12732bc53d96"
)
REQUIRED_NOTICE_MARKERS = (
    "CueSmith (BigSaltyMan/cuesmith)",
    "Apache License, Version 2.0",
    "eval/regex_unicode.mbt",
    "builtins/strings.mbt",
    "str_lower_ranges",
    "str_upper_ranges",
    "https://www.unicode.org/Public/16.0.0/ucd/CaseFolding.txt",
    "6f1f9c588eb4a5c718d9e8f93b782685e5c7fec872cf05e8e6878053599e09bb",
    "https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt",
    "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f",
    "https://www.unicode.org/Public/16.0.0/ucd/Scripts.txt",
    "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039",
    "codec/json_schema_idna_tables.mbt",
    "6db2ef4ed35f3b3de74ebc2e00404a9607f76d499f576b8d4043cf14f1ed175c",
    "builtins/html_entities.mbt",
    "LICENSES/Unicode-3.0.txt",
)
UNICODE_LICENSE_V3_TEXT = (
    "UNICODE LICENSE V3\n"
    "\n"
    "COPYRIGHT AND PERMISSION NOTICE\n"
    "\n"
    "Copyright \u00a9 1991-2026 Unicode, Inc.\n"
    "\n"
    "NOTICE TO USER: Carefully read the following legal agreement. BY\n"
    "DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR\n"
    "SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE\n"
    "TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT\n"
    "DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.\n"
    "\n"
    "Permission is hereby granted, free of charge, to any person obtaining a\n"
    "copy of data files and any associated documentation (the \"Data Files\") or\n"
    "software and any associated documentation (the \"Software\") to deal in the\n"
    "Data Files or Software without restriction, including without limitation\n"
    "the rights to use, copy, modify, merge, publish, distribute, and/or sell\n"
    "copies of the Data Files or Software, and to permit persons to whom the\n"
    "Data Files or Software are furnished to do so, provided that either (a)\n"
    "this copyright and permission notice appear with all copies of the Data\n"
    "Files or Software, or (b) this copyright and permission notice appear in\n"
    "associated Documentation.\n"
    "\n"
    "THE DATA FILES AND SOFTWARE ARE PROVIDED \"AS IS\", WITHOUT WARRANTY OF ANY\n"
    "KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF\n"
    "MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF\n"
    "THIRD PARTY RIGHTS.\n"
    "\n"
    "IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE\n"
    "BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,\n"
    "OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,\n"
    "WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,\n"
    "ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA\n"
    "FILES OR SOFTWARE.\n"
    "\n"
    "Except as contained in this notice, the name of a copyright holder shall\n"
    "not be used in advertising or otherwise to promote the sale, use or other\n"
    "dealings in these Data Files or Software without prior written\n"
    "authorization of the copyright holder.\n"
)

EDITOR_LSP_FILES: tuple[str, ...] = (
    "examples/editor-lsp/README.md",
    "examples/editor-lsp/vscode/settings.json",
    "examples/editor-lsp/neovim/cuesmith_lsp.lua",
)

COMMON_ARCHIVE_DOCS: tuple[str, ...] = (
    "LICENSE",
    "NOTICE",
    "LICENSES/Unicode-3.0.txt",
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
) -> tuple[str, list[tuple[str, bytes | None, int]]]:
    """Return (root_dir_name, sorted list of (arcname, data_or_None_for_dir, mode))."""
    validate_regular_file(binary_path, label="CLI binary")
    top_dir = f"cuesmith-v{version}-{plat}"
    bin_rel = binary_name_for_platform(plat)

    file_entries: dict[str, tuple[bytes, int]] = {}
    file_entries[f"{top_dir}/{bin_rel}"] = (binary_path.read_bytes(), 0o755)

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
    return top_dir, entries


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
    """Return {rel_path: (is_dir, posix_mode)} after strict safety validation."""
    entries: dict[str, tuple[bool, int]] = {}
    with zipfile.ZipFile(archive_path, "r") as zf:
        for info in zf.infolist():
            mode_bits = (info.external_attr >> 16) & 0xFFFF
            if stat.S_ISLNK(mode_bits):
                raise SystemExit(
                    f"zip archive {archive_path.name} contains symlink entry: {info.filename!r}"
                )
            if mode_bits != 0 and stat.S_IFMT(mode_bits) not in (0, stat.S_IFREG, stat.S_IFDIR):
                raise SystemExit(
                    f"zip archive {archive_path.name} contains non-regular/non-dir entry: {info.filename!r}"
                )
            is_dir = info.is_dir() or stat.S_ISDIR(mode_bits)
            clean = _validate_archive_entry_path(info.filename, is_dir=is_dir)
            if clean in entries:
                raise SystemExit(
                    f"zip archive {archive_path.name} contains duplicate entry: {clean!r}"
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
    unicode_key = f"{expected_root}/LICENSES/Unicode-3.0.txt"

    lic_raw = file_bytes[lic_key]
    if b"\r" in lic_raw:
        raise SystemExit(
            f"archive {archive_name} entry {lic_key} must use LF-only line endings"
        )
    if sha256_bytes(lic_raw) != APACHE_LICENSE_SHA256:
        raise SystemExit(
            f"archive {archive_name} entry {lic_key} does not match full Apache License Version 2.0 text"
        )

    unicode_raw = file_bytes[unicode_key]
    if b"\r" in unicode_raw:
        raise SystemExit(
            f"archive {archive_name} entry {unicode_key} must use LF-only line endings"
        )
    if sha256_bytes(unicode_raw) != UNICODE_LICENSE_SHA256:
        raise SystemExit(
            f"archive {archive_name} entry {unicode_key} does not match verbatim Unicode-3.0 license text"
        )

    notice_raw = file_bytes[notice_key]
    if b"\r" in notice_raw:
        raise SystemExit(
            f"archive {archive_name} entry {notice_key} must use LF-only line endings"
        )
    notice_text = notice_raw.decode("utf-8")
    if UNICODE_LICENSE_V3_TEXT not in notice_text:
        raise SystemExit(
            f"archive {archive_name} entry {notice_key} missing verbatim Unicode-3.0 license text"
        )
    for marker in REQUIRED_NOTICE_MARKERS:
        if marker not in notice_text:
            raise SystemExit(
                f"archive {archive_name} entry {notice_key} missing required attribution {marker!r}"
            )
    if expected_notice_bytes is not None and notice_raw != expected_notice_bytes:
        raise SystemExit(
            f"archive {archive_name} entry {notice_key} does not match repository NOTICE byte-for-byte"
        )


def verify_archive_safety_and_layout(
    archive_path: Path,
    *,
    expected_version: str,
    expected_notice_bytes: bytes | None = None,
) -> None:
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
        legal_targets = (
            f"{expected_root}/LICENSE",
            f"{expected_root}/NOTICE",
            f"{expected_root}/LICENSES/Unicode-3.0.txt",
        )
        _verify_legal_archive_contents(
            name,
            expected_root,
            _read_archive_member_bytes(archive_path, legal_targets),
            expected_notice_bytes=expected_notice_bytes,
        )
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
        for req in (
            "index.html",
            "styles.css",
            "app.js",
            "worker.js",
            "cuesmith-studio.js",
            "LICENSE",
            "NOTICE",
            "LICENSES/Unicode-3.0.txt",
        ):
            req_rel = f"{expected_root}/{req}"
            if req_rel not in entries or entries[req_rel][0]:
                raise SystemExit(f"web-ide archive {name} missing required file: {req_rel}")
        legal_targets = (
            f"{expected_root}/LICENSE",
            f"{expected_root}/NOTICE",
            f"{expected_root}/LICENSES/Unicode-3.0.txt",
        )
        _verify_legal_archive_contents(
            name,
            expected_root,
            _read_archive_member_bytes(archive_path, legal_targets),
            expected_notice_bytes=expected_notice_bytes,
        )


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
    for str_key in ("version", "commit", "platform", "archive", "sha256", "toolchain", "built_at_utc"):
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
    if not isinstance(data["bytes"], int) or isinstance(data["bytes"], bool) or data["bytes"] <= 0:
        raise SystemExit(f"{source_label}: 'bytes' must be a positive integer")
    expected_arc = archive_name_for(data["version"], data["platform"])
    if data["archive"] != expected_arc:
        raise SystemExit(
            f"{source_label}: archive {data['archive']!r} != expected {expected_arc!r}"
        )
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
    return archives


def package_release(
    *,
    root: Path,
    out_dir: Path,
    plat: str | None = None,
    binary_path: Path | None = None,
    version_override: str | None = None,
    commit_override: str | None = None,
    toolchain_override: str | None = None,
) -> dict[str, Any]:
    target_plat = validate_platform(plat)
    validate_dir_path(out_dir, must_exist=False)
    version = version_override or read_moon_mod_version(root)
    if not SEMVER_RE.match(version):
        raise SystemExit(f"invalid version {version!r}")
    commit = commit_override or detect_git_commit(root)
    toolchain = toolchain_override or detect_toolchain_version(root)

    if binary_path is not None:
        resolved_bin = validate_regular_file(binary_path, label="--binary")
    else:
        resolved_bin = _build_native_via_build_cli(target_plat)

    _, entries = _collect_archive_payload(root, version, target_plat, resolved_bin)
    arc_name = archive_name_for(version, target_plat)
    if target_plat.startswith("windows-"):
        arc_bytes = build_deterministic_zip_bytes(entries)
    else:
        arc_bytes = build_deterministic_targz_bytes(entries)

    digest = sha256_bytes(arc_bytes)
    byte_len = len(arc_bytes)
    arc_path = out_dir / arc_name
    atomic_write_bytes(arc_path, arc_bytes)

    build_info = {
        "version": version,
        "commit": commit,
        "platform": target_plat,
        "archive": arc_name,
        "sha256": digest,
        "bytes": byte_len,
        "toolchain": toolchain,
        "built_at_utc": utc_now_iso(),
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
    for arc in archives:
        if arc.name not in sum_map:
            raise SystemExit(f"archive {arc.name} is not covered by SHA256SUMS")
        verify_archive_safety_and_layout(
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

    if len(commits) != 1:
        raise SystemExit(f"inconsistent commit values across release metadata: {sorted(commits)}")

    return {
        "verified_archives": sorted(sum_map),
        "version": expected_version,
        "commit": next(iter(commits)),
    }


def _expect_exit(fn, *args, **kwargs) -> str:
    try:
        fn(*args, **kwargs)
    except SystemExit as exc:
        return str(exc)
    raise AssertionError(f"expected SystemExit from {fn.__name__}")


def _synthetic_notice_text() -> str:
    return (
        "CueSmith (BigSaltyMan/cuesmith)\n"
        "Copyright 2026 BigSaltyMan\n\n"
        "Licensed under the Apache License, Version 2.0 (LICENSE).\n"
        "eval/regex_unicode.mbt:\n"
        "  https://www.unicode.org/Public/16.0.0/ucd/CaseFolding.txt "
        "6f1f9c588eb4a5c718d9e8f93b782685e5c7fec872cf05e8e6878053599e09bb\n"
        "  https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt "
        "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f\n"
        "  https://www.unicode.org/Public/16.0.0/ucd/Scripts.txt "
        "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039\n"
        "builtins/strings.mbt: str_lower_ranges, str_upper_ranges\n"
        "codec/json_schema_idna_tables.mbt:\n"
        "  https://www.unicode.org/Public/idna/16.0.0/IdnaMappingTable.txt "
        "6db2ef4ed35f3b3de74ebc2e00404a9607f76d499f576b8d4043cf14f1ed175c\n"
        "builtins/html_entities.mbt: html.entities.html5 / WHATWG HTML5\n"
        "See LICENSES/Unicode-3.0.txt.\n\n"
        + UNICODE_LICENSE_V3_TEXT
    )


def _write_synthetic_repo(root: Path, *, version: str = "0.1.0") -> None:
    real_license = repo_root() / "LICENSE"
    license_bytes = real_license.read_bytes()
    assert b"\r" not in license_bytes and sha256_bytes(license_bytes) == APACHE_LICENSE_SHA256
    (root / "moon.mod").write_text(
        f'name = "BigSaltyMan/cuesmith"\nversion = "{version}"\n',
        encoding="utf-8",
        newline="\n",
    )
    (root / "LICENSE").write_bytes(license_bytes)
    (root / "NOTICE").write_text(
        _synthetic_notice_text(), encoding="utf-8", newline="\n"
    )
    (root / "LICENSES").mkdir(parents=True, exist_ok=True)
    (root / "LICENSES" / "Unicode-3.0.txt").write_text(
        UNICODE_LICENSE_V3_TEXT, encoding="utf-8", newline="\n"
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
        win_bin = bins_dir / "cuesmith.exe"
        win_bin.write_bytes(b"MZ-FAKE-WIN-CLI\n")
        lin_bin = bins_dir / "cuesmith-linux"
        lin_bin.write_bytes(b"\x7fELF-FAKE-LINUX-CLI\n")
        arm_bin = bins_dir / "cuesmith-arm64"
        arm_bin.write_bytes(b"\x7fELF-FAKE-ARM64-CLI\n")
        mac_bin = bins_dir / "cuesmith-macos"
        mac_bin.write_bytes(b"\xcf\xfa\xed\xfe-FAKE-MACOS-CLI\n")

        commit = "afec3ca000000000000000000000000000000000"

        # 1. Determinism check for .zip and .tar.gz
        out_a = tmp / "out_a"
        out_b = tmp / "out_b"
        res_win_a = package_release(
            root=fake_root,
            out_dir=out_a,
            plat="windows-x86_64",
            binary_path=win_bin,
            commit_override=commit,
            toolchain_override="moon 0.1.0-test",
        )
        res_win_b = package_release(
            root=fake_root,
            out_dir=out_b,
            plat="windows-x86_64",
            binary_path=win_bin,
            commit_override=commit,
            toolchain_override="moon 0.1.0-test",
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
            toolchain_override="moon 0.1.0-test",
        )
        res_lin_b = package_release(
            root=fake_root,
            out_dir=out_lin_b,
            plat="linux-x86_64",
            binary_path=lin_bin,
            commit_override=commit,
            toolchain_override="moon 0.1.0-test",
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
                toolchain_override="moon 0.1.0-test",
            )
            for item in stage.iterdir():
                if item.name != "SHA256SUMS":
                    shutil.copy2(item, merged_dir / item.name)

        apache_bytes = (repo_root() / "LICENSE").read_bytes()
        notice_bytes = _synthetic_notice_text().encode("utf-8")
        unicode_lic_bytes = UNICODE_LICENSE_V3_TEXT.encode("utf-8")
        web_entries: list[tuple[str, bytes | None, int]] = [
            ("cuesmith-v0.1.0-web-ide/", None, 0o755),
            ("cuesmith-v0.1.0-web-ide/LICENSES/", None, 0o755),
            ("cuesmith-v0.1.0-web-ide/LICENSE", apache_bytes, 0o644),
            ("cuesmith-v0.1.0-web-ide/LICENSES/Unicode-3.0.txt", unicode_lic_bytes, 0o644),
            ("cuesmith-v0.1.0-web-ide/NOTICE", notice_bytes, 0o644),
            ("cuesmith-v0.1.0-web-ide/app.js", b"// app\n", 0o644),
            ("cuesmith-v0.1.0-web-ide/cuesmith-studio.js", b"// studio\n", 0o644),
            ("cuesmith-v0.1.0-web-ide/index.html", b"<!doctype html>\n", 0o644),
            ("cuesmith-v0.1.0-web-ide/styles.css", b"body{}\n", 0o644),
            ("cuesmith-v0.1.0-web-ide/worker.js", b"// worker\n", 0o644),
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

        two_line_apache_bytes = b"Apache License\nVersion 2.0\n"
        unicode_only_notice_bytes = UNICODE_LICENSE_V3_TEXT.encode("utf-8")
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

    if args.merge_dir is not None or args.verify_dir is not None:
        if args.merge_dir is not None:
            results["merge"] = merge_release_dir(
                Path(args.merge_dir),
                root=root,
                version_override=args.version,
            )
        if args.verify_dir is not None:
            results["verify"] = verify_release_dir(
                Path(args.verify_dir),
                root=root,
                version_override=args.version,
                commit_override=args.commit,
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
        return 0

    out_dir = Path(args.out_dir) if args.out_dir is not None else (root / "dist")
    bin_path = Path(args.binary) if args.binary is not None else None
    pkg_res = package_release(
        root=root,
        out_dir=out_dir,
        plat=args.platform,
        binary_path=bin_path,
        version_override=args.version,
        commit_override=args.commit,
    )
    if args.as_json:
        print(json.dumps(pkg_res, indent=2, sort_keys=True))
    else:
        print(pkg_res["archive"])
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
