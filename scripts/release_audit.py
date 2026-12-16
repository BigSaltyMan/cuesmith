#!/usr/bin/env python3
"""Dual-artifact release audit for CueSmith (BigSaltyMan/cuesmith).

Performs four independent release audits with zero third-party dependencies:
  1. Git Clean Source Archive (`git archive HEAD`) integrity & hygiene check
  2. Fresh Mooncakes Package (`moon package` `.zip`) & isolated 3-target consumer build/run
  3. Metadata, License, version parity & README absolute link integrity
  4. `moon fmt --check` & `moon info` `.mbti` public interface drift check
"""

from __future__ import annotations

import argparse
import bisect
import hashlib
import io
import json
import os
import re
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest.mock
import urllib.request
import warnings
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from legal_manifest import (  # noqa: E402
    APACHE_LICENSE_SHA256,
    METASCHEMA_PROVENANCE,
    REQUIRED_LICENSE_FILES,
    REQUIRED_LICENSE_PATHS,
    REQUIRED_NOTICE_MARKERS,
    REQUIRED_README_LICENSE_URLS,
    REQUIRED_SOURCE_ATTRIBUTIONS,
    load_validated_license_bytes,
    load_validated_license_text,
    read_release_version,
    required_readme_license_urls,
    verify_metaschema_embedded_hashes,
    verify_notice_bytes,
)

EXPECTED_MODULE_NAME = "BigSaltyMan/cuesmith"
EXPECTED_LICENSE = "Apache-2.0"
MAX_FILE_BYTES = 2 * 1024 * 1024  # 2 MiB
CONSUMER_TARGETS = ("wasm-gc", "js", "native")

REQUIRED_GIT_ARCHIVE_FILES = (
    ".gitattributes",
    ".github/workflows/pages.yml",
    ".github/workflows/release.yml",
    "LICENSE",
    "NOTICE",
    *REQUIRED_LICENSE_PATHS,
    "README.md",
    "README.zh-CN.md",
    "CHANGELOG.md",
    "SECURITY.md",
    "moon.mod",
    "cuesmith.mbt",
    "cuesmith_test.mbt",
    "eval/regex_unicode.mbt",
    "builtins/html_entities.mbt",
    "builtins/html.mbt",
    "builtins/strings.mbt",
    "builtins/strconv.mbt",
    "builtins/net_time_regexp.mbt",
    "builtins/uuid.mbt",
    "builtins/math_struct.mbt",
    "codec/json_schema_idna.mbt",
    "codec/json_schema_idna_tables.mbt",
    "codec/json_schema_metaschema.mbt",
    "codec/json_schema_wbtest.mbt",
    "codec/json_schema_test.mbt",
    "cli/cli_test.mbt",
    "docs/architecture.md",
    "docs/assets/web-ide-compat.png",
    "docs/assets/web-ide-ide.png",
    "docs/benchmarks.md",
    "docs/builtins.md",
    "docs/cli-install.md",
    "docs/cli.md",
    "docs/contest-acceptance.md",
    "docs/language-support.md",
    "docs/release-checklist.md",
    "examples/basic-vet/main.mbt",
    "examples/lib-modsys-graph/moon.work",
    "examples/lib-modsys-graph/moon.mod",
    "examples/lib-modsys-graph/moon.pkg",
    "examples/lib-modsys-graph/main.mbt",
    "examples/lib-modsys-graph/README.md",
    "examples/lib-schema-diff/moon.work",
    "examples/lib-schema-diff/moon.mod",
    "examples/lib-schema-diff/moon.pkg",
    "examples/lib-schema-diff/main.mbt",
    "examples/lib-schema-diff/README.md",
    "examples/k8s-template/base.cue",
    "examples/json-schema-import/service.schema.json",
    "examples/multi-pkg-mod/cue.mod/module.cue",
    "examples/schema-compat-gate/openapi-v1.yaml",
    "examples/schema-compat-gate/openapi-v2.yaml",
    "examples/web-ide/index.html",
    "examples/web-ide/README.md",
    "examples/editor-lsp/README.md",
    "scripts/acceptance.py",
    "scripts/bench.py",
    "scripts/bench_lsp.py",
    "scripts/build_cli.py",
    "scripts/build_studio.py",
    "scripts/install_moonbit_pinned.py",
    "scripts/legal_manifest.py",
    "scripts/test_cli_native.py",
    "scripts/test_docs_examples.py",
    "scripts/test_examples.py",
    "scripts/test_lsp_e2e.py",
    "scripts/test_studio.py",
    "scripts/differential_oracle.py",
    "scripts/package_release.py",
    "scripts/release_audit.py",
    "scripts/verify_registry_consumer.py",
    "modsys/modsys.mbt",
    "trim/trim.mbt",
    "compat/compat.mbt",
    "codec/openapi.mbt",
    "lsp/server.mbt",
    "lsp/pkg.generated.mbti",
    "cmd/cuesmith/main.mbt",
    "cmd/cuesmith/io_native.c",
    "cmd/studio/studio.mbt",
    "testdata/oracle/01_scalars_bounds.json",
    "testdata/oracle/09_modsys_packages.json",
    "testdata/oracle/10_trim.json",
    "testdata/lsp/basic_session.json",
)

FORBIDDEN_GIT_DIRS = ("__pycache__", "_build", "target", ".agents")
FORBIDDEN_GIT_PATHS = ("examples/web-ide/cuesmith-studio.js",)
FORBIDDEN_GIT_EXTS = (".pyc", ".exe", ".dll", ".so", ".dylib")

REQUIRED_PKG_FILES = (
    "moon.mod",
    "LICENSE",
    "NOTICE",
    *REQUIRED_LICENSE_PATHS,
    "README.md",
    "README.zh-CN.md",
    "CHANGELOG.md",
    "SECURITY.md",
    "cuesmith.mbt",
    "cuesmith_test.mbt",
    "eval/regex_unicode.mbt",
    "builtins/html_entities.mbt",
    "builtins/html.mbt",
    "builtins/strings.mbt",
    "builtins/strconv.mbt",
    "builtins/net_time_regexp.mbt",
    "builtins/uuid.mbt",
    "builtins/math_struct.mbt",
    "codec/json_schema_idna.mbt",
    "codec/json_schema_idna_tables.mbt",
    "codec/json_schema_metaschema.mbt",
    "codec/json_schema_wbtest.mbt",
    "codec/json_schema_test.mbt",
    "cli/cli_test.mbt",
    "modsys/modsys.mbt",
    "trim/trim.mbt",
    "compat/compat.mbt",
    "cli/cli.mbt",
    "lsp/server.mbt",
    "codec/json_schema.mbt",
    "codec/openapi.mbt",
    "pkg.generated.mbti",
    "syntax/pkg.generated.mbti",
    "eval/pkg.generated.mbti",
    "modsys/pkg.generated.mbti",
    "trim/pkg.generated.mbti",
    "codec/pkg.generated.mbti",
    "builtins/pkg.generated.mbti",
    "compat/pkg.generated.mbti",
    "cli/pkg.generated.mbti",
    "lsp/pkg.generated.mbti",
)

FORBIDDEN_PKG_DIRS = (
    "cmd",
    "scripts",
    "testdata",
    "examples",
    "docs",
    ".git",
    ".github",
    ".agents",
    "_build",
    "target",
    "__pycache__",
    "dist",
)
FORBIDDEN_PKG_EXACT = ("PLAN.md", "PLAN_DEC2026.md", ".gitattributes")
FORBIDDEN_PKG_EXTS = (".pyc", ".exe", ".dll", ".so", ".dylib")

EXPECTED_MBTI_FILES = (
    "pkg.generated.mbti",
    "syntax/pkg.generated.mbti",
    "eval/pkg.generated.mbti",
    "modsys/pkg.generated.mbti",
    "trim/pkg.generated.mbti",
    "codec/pkg.generated.mbti",
    "builtins/pkg.generated.mbti",
    "compat/pkg.generated.mbti",
    "cli/pkg.generated.mbti",
    "lsp/pkg.generated.mbti",
)

# Constructed so this audit script never self-matches its own regex literals.
SECRET_PATTERNS: tuple[tuple[str, re.Pattern[str]], ...] = (
    (
        "OpenAI/Stripe secret key",
        re.compile(r"\b" + "sk" + r"-(?:proj-|live-|test-)?[A-Za-z0-9_-]{20,}\b"),
    ),
    (
        "GitHub classic token",
        re.compile(r"\b" + "gh" + r"[pousr]_[A-Za-z0-9]{20,}\b"),
    ),
    (
        "GitHub fine-grained PAT",
        re.compile(r"\b" + "github_" + r"pat_[A-Za-z0-9_]{22,}\b"),
    ),
    (
        "AWS Access Key ID",
        re.compile(r"\b" + "AK" + r"IA[0-9A-Z]{16}\b"),
    ),
    (
        "Google API key",
        re.compile(r"\b" + "AI" + r"za[0-9A-Za-z_-]{35}\b"),
    ),
    (
        "Private key block",
        re.compile("-----BEGIN " + r"(?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    ),
    (
        "Hardcoded secret env assignment",
        re.compile(
            r"\b(?:"
            + "OPENAI" + "_API_KEY|"
            + "ANTHROPIC" + "_API_KEY|"
            + "AWS_SECRET" + "_ACCESS_KEY|"
            + "GITHUB" + "_TOKEN"
            + r")\s*=\s*['\"]?(?!\$\{)(?!<)[A-Za-z0-9_./+-]{8,}['\"]?"
        ),
    ),
)


def sanitize_surrogates(text: str) -> str:
    """Format lone surrogate code points into printable escapes safe for UTF-8 and JSON."""
    if not any(0xD800 <= ord(ch) <= 0xDFFF for ch in text):
        return text
    out: list[str] = []
    for ch in text:
        code = ord(ch)
        if 0xDC80 <= code <= 0xDCFF:
            out.append(f"\\x{code - 0xDC00:02x}")
        elif 0xD800 <= code <= 0xDFFF:
            out.append(f"\\u{code:04x}")
        else:
            out.append(ch)
    return "".join(out)


def sanitize_for_json(value: Any) -> Any:
    """Recursively sanitize lone surrogates in values destined for JSON serialization."""
    if isinstance(value, str):
        return sanitize_surrogates(value)
    if isinstance(value, list):
        return [sanitize_for_json(v) for v in value]
    if isinstance(value, tuple):
        return [sanitize_for_json(v) for v in value]
    if isinstance(value, dict):
        return {sanitize_surrogates(str(k)): sanitize_for_json(v) for k, v in value.items()}
    return value


@dataclass
class AuditSectionResult:
    name: str
    passed: bool = True
    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)
    details: dict[str, Any] = field(default_factory=dict)

    def fail(self, message: str) -> None:
        self.passed = False
        self.errors.append(sanitize_surrogates(message))

    def warn(self, message: str) -> None:
        self.warnings.append(sanitize_surrogates(message))

    def to_dict(self) -> dict[str, Any]:
        return {
            "name": sanitize_surrogates(self.name),
            "passed": self.passed,
            "errors": [sanitize_surrogates(e) for e in self.errors],
            "warnings": [sanitize_surrogates(w) for w in self.warnings],
            "details": sanitize_for_json(self.details),
        }


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def norm_rel_path(path_str: str) -> str:
    p = path_str.replace("\\", "/")
    while p.startswith("./"):
        p = p[2:]
    return p


def decode_git_path_bytes(raw: bytes) -> str:
    """Decode raw Git path bytes using os.fsdecode (lossless surrogateescape fallback)."""
    if os.name == "posix":
        return os.fsdecode(raw)
    try:
        return os.fsdecode(raw)
    except UnicodeDecodeError:
        return raw.decode("utf-8", errors="surrogateescape")


def _strip_leading_dot_slash(path_str: str) -> str:
    """Strip benign leading './' prefixes without rewriting literal backslashes."""
    while path_str.startswith("./"):
        path_str = path_str[2:]
    return path_str


def parse_git_nul_paths(raw: bytes) -> list[str]:
    """Parse NUL-delimited Git path output (`git ls-files -z`) via os.fsdecode.

    Git always emits `/` as the directory separator, so any `\\` byte is a
    literal backslash in a POSIX filename and must be preserved verbatim.
    """
    paths: list[str] = []
    for chunk in raw.split(b"\x00"):
        if not chunk:
            continue
        rel = _strip_leading_dot_slash(decode_git_path_bytes(chunk))
        if rel:
            paths.append(rel)
    return paths


def parse_git_status_porcelain_z(raw: bytes) -> list[str]:
    """Parse `git status --porcelain -z` output via os.fsdecode without rewriting `\\`."""
    entries: list[str] = []
    tokens = raw.split(b"\x00")
    idx = 0
    while idx < len(tokens):
        tok = tokens[idx]
        idx += 1
        if not tok:
            continue
        if len(tok) >= 3 and tok[2:3] == b" ":
            xy = decode_git_path_bytes(tok[:2])
            path = _strip_leading_dot_slash(decode_git_path_bytes(tok[3:]))
            if ("R" in xy or "C" in xy) and idx < len(tokens):
                orig = _strip_leading_dot_slash(decode_git_path_bytes(tokens[idx]))
                idx += 1
                entries.append(f"{xy} {orig} -> {path}")
            else:
                entries.append(f"{xy} {path}")
        else:
            entries.append(decode_git_path_bytes(tok))
    return entries


def find_symlink_component(base_dir: Path, rel: str) -> str | None:
    """Return the first symlink path component under `base_dir` for `rel`, or None."""
    cur = base_dir
    parts = Path(rel).parts
    for idx, part in enumerate(parts):
        cur = cur / part
        if cur.is_symlink():
            return "/".join(parts[: idx + 1])
    return None


def run_cmd(
    cmd: list[str],
    *,
    cwd: Path,
    binary: bool = False,
    timeout: int = 300,
) -> subprocess.CompletedProcess[Any]:
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=not binary,
        encoding=None if binary else "utf-8",
        errors=None if binary else "replace",
        timeout=timeout,
    )


def parse_moon_mod(path: Path) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    fields: dict[str, str] = {}
    for line in text.splitlines():
        m = re.match(r'^\s*([A-Za-z0-9_-]+)\s*=\s*"([^"]*)"\s*$', line)
        if m:
            fields[m.group(1)] = m.group(2)
    return fields


_DRIVE_PREFIX_RE = re.compile(r"^[A-Za-z]:")


def validate_archive_entry_path(
    raw_name: str,
    *,
    is_dir: bool,
) -> tuple[str | None, str | None]:
    """Validate and normalize a raw TAR/ZIP entry name strictly as a relative POSIX path.

    Returns `(normalized_posix_rel, error_reason)`.
    - Returns `("", None)` for a benign root directory entry (`"."` or `"./"`).
    - Returns `(None, reason)` if `raw_name` contains a literal backslash `\\`, NUL byte,
      leading `/`, Windows drive prefix, `..` traversal component, invalid trailing `/`,
      a colon `:` (NTFS alternate data stream / drive alias), or any path segment
      ending with `.` or `' '` (Win32 normalization collision).
    """
    if "\x00" in raw_name:
        return None, "contains NUL byte"
    if "\\" in raw_name:
        return None, "contains literal backslash '\\'"
    if raw_name.startswith("/"):
        return None, "starts with leading '/'"
    if _DRIVE_PREFIX_RE.match(raw_name):
        return None, "contains drive prefix"

    if not is_dir and raw_name.endswith("/"):
        return None, "non-directory entry ends with '/'"

    trimmed = raw_name.rstrip("/") if is_dir else raw_name
    if not trimmed or trimmed == ".":
        if is_dir:
            return "", None
        return None, "empty or '.' non-directory entry"

    raw_parts = trimmed.split("/")
    norm_parts: list[str] = []
    for part in raw_parts:
        if part == "..":
            return None, "contains '..' traversal component"
        if part in ("", "."):
            continue
        if not norm_parts and _DRIVE_PREFIX_RE.match(part):
            return None, "contains drive prefix"
        if ":" in part:
            return (
                None,
                f"path segment {part!r} contains forbidden ':' (NTFS ADS / drive alias)",
            )
        if part.endswith((".", " ")):
            return None, f"path segment {part!r} ends with trailing '.' or space"
        norm_parts.append(part)

    if not norm_parts:
        if is_dir:
            return "", None
        return None, "normalizes to empty path"

    if _DRIVE_PREFIX_RE.match(norm_parts[0]):
        return None, "contains drive prefix"

    return "/".join(norm_parts), None


class _ArchivePathTracker:
    """Tracks normalized POSIX paths and case-folded keys to detect archive collisions."""

    def __init__(self) -> None:
        self.exact: dict[str, tuple[str, str]] = {}
        self.folded: dict[str, tuple[str, str, str]] = {}
        self.implicit_dirs_folded: dict[str, tuple[str, str]] = {}

    def record(self, rel: str, raw_name: str, kind: str) -> str | None:
        """Record an entry; return an error message if it duplicates or collides with an earlier entry."""
        folded = rel.lower()

        if rel in self.exact:
            prev_raw, prev_kind = self.exact[rel]
            return (
                f"duplicate/colliding entry {raw_name!r} ({kind}) "
                f"conflicts with earlier entry {prev_raw!r} ({prev_kind}) "
                f"[normalized={rel!r}]"
            )

        if folded in self.folded:
            prev_rel, prev_raw, prev_kind = self.folded[folded]
            return (
                f"case-insensitive path collision: {raw_name!r} ({kind}) "
                f"conflicts with earlier entry {prev_raw!r} ({prev_kind}) "
                f"[both fold to {folded!r}, normalized={rel!r} vs {prev_rel!r}]"
            )

        if kind != "dir" and folded in self.implicit_dirs_folded:
            anc_rel, child_raw = self.implicit_dirs_folded[folded]
            return (
                f"file/directory path collision: {raw_name!r} ({kind}) "
                f"conflicts with directory prefix {anc_rel!r} of earlier entry {child_raw!r}"
            )

        parts = rel.split("/")
        for depth in range(1, len(parts)):
            anc = "/".join(parts[:depth])
            anc_folded = anc.lower()
            if anc_folded in self.folded:
                prev_rel, prev_raw, prev_kind = self.folded[anc_folded]
                if prev_kind != "dir":
                    return (
                        f"file/directory path collision: {raw_name!r} ({kind}) "
                        f"uses earlier non-directory entry {prev_raw!r} ({prev_kind}) as parent directory"
                    )
                if prev_rel != anc:
                    return (
                        f"case-insensitive directory collision: {raw_name!r} uses directory "
                        f"{anc!r} which conflicts with earlier directory {prev_raw!r}"
                    )
            if anc_folded in self.implicit_dirs_folded:
                prev_anc, prev_child_raw = self.implicit_dirs_folded[anc_folded]
                if prev_anc != anc:
                    return (
                        f"case-insensitive directory collision: {raw_name!r} uses directory "
                        f"{anc!r} which conflicts with directory {prev_anc!r} of earlier entry {prev_child_raw!r}"
                    )
            else:
                self.implicit_dirs_folded[anc_folded] = (anc, raw_name)

        if kind == "dir" and folded in self.implicit_dirs_folded:
            prev_anc, prev_child_raw = self.implicit_dirs_folded[folded]
            if prev_anc != rel:
                return (
                    f"case-insensitive directory collision: directory {raw_name!r} "
                    f"conflicts with directory {prev_anc!r} of earlier entry {prev_child_raw!r}"
                )

        self.exact[rel] = (raw_name, kind)
        self.folded[folded] = (rel, raw_name, kind)
        return None


def safe_extract_tar(
    tar_bytes: bytes,
    dest: Path,
    *,
    res: AuditSectionResult | None = None,
    label: str = "git archive HEAD",
    preserve_mode: bool = False,
    tar_mode: str = "r:",
) -> list[str]:
    """Extract only regular files from a TAR archive, rejecting unsafe paths, collisions, and non-regulars."""
    dest_resolved = dest.resolve()
    extracted_files: list[str] = []
    rejected_paths: set[str] = set()
    tracker = _ArchivePathTracker()
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode=tar_mode) as tf:
        for member in tf.getmembers():
            raw_name = member.name
            is_dir = member.isdir()
            rel, path_err = validate_archive_entry_path(raw_name, is_dir=is_dir)
            if path_err is not None or rel is None:
                msg = f"[{label}] unsafe TAR entry path {raw_name!r}: {path_err}"
                if res is not None:
                    res.fail(msg)
                    continue
                raise ValueError(msg)
            if not rel:
                continue

            kind = "dir" if is_dir else ("file" if member.isreg() else "special")
            collision_err = tracker.record(rel, raw_name, kind)
            if collision_err is not None:
                msg = f"[{label}] TAR {collision_err}"
                if res is not None:
                    res.fail(msg)
                    rejected_paths.add(rel)
                    continue
                raise ValueError(msg)

            target = (dest_resolved / rel).resolve()
            try:
                target.relative_to(dest_resolved)
            except ValueError:
                msg = f"[{label}] unsafe TAR entry escapes extraction root: {raw_name!r}"
                if res is not None:
                    res.fail(msg)
                    rejected_paths.add(rel)
                    continue
                raise ValueError(msg)

            if member.issym():
                msg = f"[{label}] forbidden symlink entry in TAR archive: {rel} -> {member.linkname}"
                if res is not None:
                    res.fail(msg)
                    rejected_paths.add(rel)
                    continue
                raise ValueError(msg)
            if member.islnk():
                msg = f"[{label}] forbidden hardlink entry in TAR archive: {rel} -> {member.linkname}"
                if res is not None:
                    res.fail(msg)
                    rejected_paths.add(rel)
                    continue
                raise ValueError(msg)
            if is_dir:
                target.mkdir(parents=True, exist_ok=True)
            elif member.isreg():
                if rel in rejected_paths:
                    continue
                target.parent.mkdir(parents=True, exist_ok=True)
                src = tf.extractfile(member)
                if src is None:
                    msg = f"[{label}] unable to read regular TAR entry: {rel}"
                    if res is not None:
                        res.fail(msg)
                        rejected_paths.add(rel)
                        continue
                    raise ValueError(msg)
                with src, open(target, "wb") as out:
                    out.write(src.read())
                    if preserve_mode and os.name == "posix":
                        os.fchmod(out.fileno(), stat.S_IMODE(member.mode) & 0o777)
                extracted_files.append(rel)
            else:
                msg = (
                    f"[{label}] forbidden non-regular TAR entry "
                    f"(type={member.type!r}): {rel}"
                )
                if res is not None:
                    res.fail(msg)
                    rejected_paths.add(rel)
                    continue
                raise ValueError(msg)
    return sorted(p for p in extracted_files if p not in rejected_paths)


def _read_zip_raw_entry_names(
    zip_path: Path,
    zf: zipfile.ZipFile,
    infos: list[zipfile.ZipInfo],
) -> list[tuple[str, str]]:
    """Read raw Central Directory and Local File Header filenames to bypass Windows os.sep mangling.

    Fails closed by raising `ValueError` if any Local File Header (or Central
    Directory header) is truncated or has an invalid signature.
    """
    cd_names: list[str] = []
    lfh_names: list[str] = []
    with open(zip_path, "rb") as fp:
        file_size = os.fstat(fp.fileno()).st_size
        start_dir = getattr(zf, "start_dir", None)
        cd_bound = (
            start_dir
            if (isinstance(start_dir, int) and 0 <= start_dir <= file_size)
            else file_size
        )
        if isinstance(start_dir, int) and start_dir >= 0:
            fp.seek(start_dir)
            for idx, info in enumerate(infos):
                hdr = fp.read(46)
                if len(hdr) < 46 or hdr[:4] != b"PK\x01\x02":
                    raise ValueError(
                        f"corrupt or truncated zip central directory header for "
                        f"{info.filename!r} at entry {idx}"
                    )
                flags = int.from_bytes(hdr[8:10], "little")
                name_len = int.from_bytes(hdr[28:30], "little")
                extra_len = int.from_bytes(hdr[30:32], "little")
                comment_len = int.from_bytes(hdr[32:34], "little")
                raw_bytes = fp.read(name_len)
                if len(raw_bytes) < name_len:
                    raise ValueError(
                        f"truncated zip central directory filename for {info.filename!r} "
                        f"at entry {idx} (expected {name_len} bytes, got {len(raw_bytes)})"
                    )
                cd_tail_len = extra_len + comment_len
                cd_tail = fp.read(cd_tail_len)
                if len(cd_tail) < cd_tail_len:
                    raise ValueError(
                        f"truncated zip central directory extra/comment for {info.filename!r} "
                        f"at entry {idx} (expected {cd_tail_len} bytes, got {len(cd_tail)})"
                    )
                encoding = "utf-8" if (flags & 0x800) else "cp437"
                cd_names.append(raw_bytes.decode(encoding, errors="surrogateescape"))

        seen_offsets: set[int] = set()
        for info in infos:
            if info.header_offset < 0 or info.header_offset >= cd_bound:
                raise ValueError(
                    f"corrupt zip local file header for {info.filename!r}: "
                    f"out-of-range offset {info.header_offset} (central directory at {cd_bound})"
                )
            if info.header_offset in seen_offsets:
                raise ValueError(
                    f"overlapping zip local file header offset {info.header_offset} "
                    f"for {info.filename!r}"
                )
            seen_offsets.add(info.header_offset)

        sorted_bounds = sorted(seen_offsets)
        sorted_bounds.append(cd_bound)

        for info in infos:
            next_bound = sorted_bounds[bisect.bisect_right(sorted_bounds, info.header_offset)]
            fp.seek(info.header_offset)
            hdr = fp.read(30)
            if len(hdr) < 30 or hdr[:4] != b"PK\x03\x04":
                raise ValueError(
                    f"corrupt or truncated zip local file header for {info.filename!r} "
                    f"at offset {info.header_offset}"
                )
            flags = int.from_bytes(hdr[6:8], "little")
            name_len = int.from_bytes(hdr[26:28], "little")
            extra_len = int.from_bytes(hdr[28:30], "little")
            if info.header_offset + 30 + name_len > next_bound:
                raise ValueError(
                    f"zip local file header filename for {info.filename!r} "
                    f"at offset {info.header_offset} overflows entry boundary {next_bound}"
                )
            raw_bytes = fp.read(name_len)
            if len(raw_bytes) < name_len:
                raise ValueError(
                    f"truncated zip local file header filename for {info.filename!r} "
                    f"at offset {info.header_offset} (expected {name_len} bytes, got {len(raw_bytes)})"
                )
            lfh_end = info.header_offset + 30 + name_len + extra_len
            if lfh_end > next_bound:
                raise ValueError(
                    f"zip local file header extra field for {info.filename!r} "
                    f"at offset {info.header_offset} overflows entry boundary {next_bound} "
                    f"(header ends at {lfh_end})"
                )
            extra_bytes = fp.read(extra_len)
            if len(extra_bytes) < extra_len:
                raise ValueError(
                    f"truncated zip local file header extra field for {info.filename!r} "
                    f"at offset {info.header_offset} (expected {extra_len} bytes, got {len(extra_bytes)})"
                )
            if info.compress_size < 0 or lfh_end + info.compress_size > next_bound:
                raise ValueError(
                    f"zip local file header payload for {info.filename!r} "
                    f"at offset {info.header_offset} overflows entry boundary {next_bound}"
                )
            encoding = "utf-8" if (flags & 0x800) else "cp437"
            lfh_names.append(raw_bytes.decode(encoding, errors="surrogateescape"))

    if len(cd_names) != len(infos):
        cd_names = [info.filename for info in infos]
    return list(zip(cd_names, lfh_names))


def inspect_zip_regular_files(
    zip_path: Path,
    res: AuditSectionResult,
) -> list[str]:
    """Inspect all ZipInfo entries, rejecting unsafe paths, collisions, symlinks & non-regular files."""
    regular_files: list[str] = []
    rejected_paths: set[str] = set()
    tracker = _ArchivePathTracker()
    with zipfile.ZipFile(zip_path, "r") as zf:
        infos = zf.infolist()
        try:
            raw_pairs = _read_zip_raw_entry_names(zip_path, zf, infos)
        except ValueError as exc:
            res.fail(f"Mooncakes zip header verification failed: {exc}")
            return []
        for info, (cd_raw_name, lfh_raw_name) in zip(infos, raw_pairs):
            raw_name = cd_raw_name
            unix_mode = (info.external_attr >> 16) & 0xFFFF
            file_type = stat.S_IFMT(unix_mode)
            is_symlink = stat.S_ISLNK(unix_mode)
            is_dir = (not is_symlink) and (
                raw_name.endswith("/")
                or info.is_dir()
                or stat.S_ISDIR(unix_mode)
                or (file_type == 0 and bool(info.external_attr & 0x10))
            )

            if cd_raw_name != lfh_raw_name:
                res.fail(
                    f"unsafe zip entry header mismatch: central directory {cd_raw_name!r} "
                    f"!= local header {lfh_raw_name!r}"
                )
                continue

            rel, path_err = validate_archive_entry_path(raw_name, is_dir=is_dir)
            if path_err is not None or rel is None:
                res.fail(f"unsafe zip entry path {raw_name!r}: {path_err}")
                continue
            info_rel, info_err = validate_archive_entry_path(info.filename, is_dir=is_dir)
            if info_err is not None or info_rel is None:
                res.fail(f"unsafe zip entry path {info.filename!r}: {info_err}")
                continue
            if not rel:
                continue

            is_other_special = (
                (not is_symlink)
                and (not is_dir)
                and file_type != 0
                and not stat.S_ISREG(unix_mode)
            )
            kind = "dir" if is_dir else ("special" if (is_symlink or is_other_special) else "file")
            collision_err = tracker.record(rel, raw_name, kind)
            if collision_err is not None:
                res.fail(f"Mooncakes zip {collision_err}")
                rejected_paths.add(rel)
                continue

            if is_symlink:
                res.fail(f"Mooncakes zip contains forbidden symlink entry: {rel}")
                rejected_paths.add(rel)
                continue
            if is_dir:
                continue
            if is_other_special:
                res.fail(
                    f"Mooncakes zip contains forbidden non-regular entry "
                    f"(mode=0o{unix_mode:o}): {rel}"
                )
                rejected_paths.add(rel)
                continue

            regular_files.append(rel)
    return sorted(p for p in regular_files if p not in rejected_paths)


def safe_extract_zip(
    zip_path: Path,
    dest: Path,
    *,
    preserve_mode: bool = False,
) -> list[str]:
    """Extract only regular files from a ZIP archive, rejecting unsafe paths, collisions & non-regulars."""
    dest_resolved = dest.resolve()
    extracted_files: list[str] = []
    tracker = _ArchivePathTracker()
    with zipfile.ZipFile(zip_path, "r") as zf:
        infos = zf.infolist()
        raw_pairs = _read_zip_raw_entry_names(zip_path, zf, infos)
        for info, (cd_raw_name, lfh_raw_name) in zip(infos, raw_pairs):
            raw_name = cd_raw_name
            unix_mode = (info.external_attr >> 16) & 0xFFFF
            file_type = stat.S_IFMT(unix_mode)
            is_symlink = stat.S_ISLNK(unix_mode)
            is_dir = (not is_symlink) and (
                raw_name.endswith("/")
                or info.is_dir()
                or stat.S_ISDIR(unix_mode)
                or (file_type == 0 and bool(info.external_attr & 0x10))
            )

            if cd_raw_name != lfh_raw_name:
                raise ValueError(
                    f"unsafe zip entry header mismatch: central directory {cd_raw_name!r} "
                    f"!= local header {lfh_raw_name!r}"
                )

            rel, path_err = validate_archive_entry_path(raw_name, is_dir=is_dir)
            if path_err is not None or rel is None:
                raise ValueError(f"unsafe zip entry path {raw_name!r}: {path_err}")
            info_rel, info_err = validate_archive_entry_path(info.filename, is_dir=is_dir)
            if info_err is not None or info_rel is None:
                raise ValueError(f"unsafe zip entry path {info.filename!r}: {info_err}")
            if not rel:
                continue

            is_other_special = (
                (not is_symlink)
                and (not is_dir)
                and file_type != 0
                and not stat.S_ISREG(unix_mode)
            )
            kind = "dir" if is_dir else ("special" if (is_symlink or is_other_special) else "file")
            collision_err = tracker.record(rel, raw_name, kind)
            if collision_err is not None:
                raise ValueError(f"zip {collision_err}")

            target = (dest_resolved / rel).resolve()
            target.relative_to(dest_resolved)

            if is_symlink:
                raise ValueError(f"forbidden symlink entry in zip: {raw_name!r}")
            if is_dir:
                target.mkdir(parents=True, exist_ok=True)
                continue
            if is_other_special:
                raise ValueError(
                    f"forbidden non-regular zip entry (mode=0o{unix_mode:o}): {raw_name!r}"
                )

            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info, "r") as src, open(target, "wb") as out:
                out.write(src.read())
                if preserve_mode and os.name == "posix":
                    file_perm = stat.S_IMODE(unix_mode) & 0o777
                    if file_perm != 0:
                        os.fchmod(out.fileno(), file_perm)
            extracted_files.append(rel)
    return sorted(extracted_files)


def scan_files_for_hygiene(
    base_dir: Path,
    rel_paths: list[str],
    label: str,
    res: AuditSectionResult,
) -> None:
    for rel in rel_paths:
        parts = Path(rel).parts
        for forbidden_dir in FORBIDDEN_GIT_DIRS:
            if forbidden_dir in parts:
                res.fail(f"[{label}] forbidden directory '{forbidden_dir}/' present: {rel}")
                break
        if rel in FORBIDDEN_GIT_PATHS:
            res.fail(f"[{label}] forbidden generated artifact present: {rel}")
        lower = rel.lower()
        for ext in FORBIDDEN_GIT_EXTS:
            if lower.endswith(ext):
                res.fail(f"[{label}] forbidden binary/bytecode extension '{ext}': {rel}")
                break

        sym_comp = find_symlink_component(base_dir, rel)
        if sym_comp is not None:
            res.fail(f"[{label}] forbidden symlink present: {sym_comp}")
            continue

        full = base_dir / rel
        try:
            st = full.lstat()
        except OSError as exc:
            res.fail(f"[{label}] expected regular file is missing or unreadable: {rel} ({exc})")
            continue
        if stat.S_ISLNK(st.st_mode):
            res.fail(f"[{label}] forbidden symlink present: {rel}")
            continue
        if not stat.S_ISREG(st.st_mode):
            res.fail(f"[{label}] forbidden non-regular file entry: {rel}")
            continue

        size = st.st_size
        if size > MAX_FILE_BYTES:
            res.fail(
                f"[{label}] oversized file (> {MAX_FILE_BYTES} bytes): {rel} ({size} bytes)"
            )
        raw = full.read_bytes()
        if b"\x00" in raw[:8192]:
            # Skip binary text scanning if a valid non-text file ever appears
            continue
        text = raw.decode("utf-8", errors="ignore")
        for secret_name, pat in SECRET_PATTERNS:
            m = pat.search(text)
            if m:
                line_no = text.count("\n", 0, m.start()) + 1
                res.fail(
                    f"[{label}] potential secret ({secret_name}) detected in {rel}:{line_no}"
                )


def _extract_leading_comment_header(source_text: str) -> str:
    """Return contiguous leading `//` comment lines stripped of `// ` / `//` prefixes."""
    stripped_lines: list[str] = []
    for raw_line in source_text.replace("\r\n", "\n").splitlines():
        if raw_line.startswith("// "):
            stripped_lines.append(raw_line[3:])
        elif raw_line == "//":
            stripped_lines.append("")
        elif raw_line.startswith("//"):
            stripped_lines.append(raw_line[2:])
        else:
            break
    if not stripped_lines:
        return ""
    return "\n".join(stripped_lines) + "\n"


def _load_validated_apache_license_bytes() -> bytes:
    lic_bytes = (repo_root() / "LICENSE").read_bytes()
    assert b"\r" not in lic_bytes, "repo LICENSE must use LF-only line endings"
    assert hashlib.sha256(lic_bytes).hexdigest() == APACHE_LICENSE_SHA256, (
        "repo LICENSE SHA-256 mismatch"
    )
    return lic_bytes


def _verify_legal_payloads(
    label: str,
    *,
    payloads: dict[str, bytes],
    expected_notice_bytes: bytes | None = None,
    res: AuditSectionResult,
) -> None:
    """Validate Apache-2.0 LICENSE, all third-party LICENSES/*.txt, NOTICE, and source attributions."""
    real_root = repo_root()
    license_bytes = payloads.get("LICENSE")
    if license_bytes is not None:
        if b"\r" in license_bytes:
            res.fail(f"{label}: LICENSE must use LF-only line endings")
        elif hashlib.sha256(license_bytes).hexdigest() != APACHE_LICENSE_SHA256:
            res.fail(
                f"{label}: LICENSE does not match full Apache License Version 2.0 text"
            )

    for rel_lic, expected_sha, lic_label in REQUIRED_LICENSE_FILES:
        payload = payloads.get(rel_lic)
        if payload is not None:
            if b"\r" in payload:
                res.fail(f"{label}: {rel_lic} must use LF-only line endings")
            elif hashlib.sha256(payload).hexdigest() != expected_sha:
                res.fail(
                    f"{label}: {rel_lic} does not match verbatim {lic_label} license text"
                )

    notice_bytes = payloads.get("NOTICE")
    if notice_bytes is not None:
        for err in verify_notice_bytes(
            notice_bytes,
            label=label,
            repo_root=real_root,
            expected_notice_bytes=expected_notice_bytes,
        ):
            res.fail(err)

    for (
        src_rel,
        header_only,
        markers,
        verbatim_lic_rel,
        forbidden_markers,
    ) in REQUIRED_SOURCE_ATTRIBUTIONS:
        src_bytes = payloads.get(src_rel)
        if src_bytes is None:
            continue
        full_text = src_bytes.decode("utf-8", errors="replace")
        check_text = (
            _extract_leading_comment_header(full_text) if header_only else full_text
        )
        for marker in markers:
            if marker not in check_text:
                res.fail(
                    f"{label}: {src_rel} missing required attribution marker: {marker!r}"
                )
        if verbatim_lic_rel is not None:
            verbatim_text = load_validated_license_text(verbatim_lic_rel, root=real_root)
            if verbatim_text not in check_text:
                res.fail(
                    f"{label}: {src_rel} header missing full verbatim license text ({verbatim_lic_rel})"
                )
        for bad_marker in forbidden_markers:
            if bad_marker in full_text:
                res.fail(
                    f"{label}: {src_rel} contains forbidden unlicensed symbol: {bad_marker!r}"
                )
        if src_rel == "codec/json_schema_metaschema.mbt":
            for meta_err in verify_metaschema_embedded_hashes(full_text, label=label):
                res.fail(meta_err)


def _synthetic_legal_file_bytes(rel: str, *, version: str | None = None) -> bytes:
    real_root = repo_root()
    eff_ver = version or read_release_version(real_root)
    if rel == "moon.mod":
        return (
            f'name = "{EXPECTED_MODULE_NAME}"\n'
            f'version = "{eff_ver}"\n'
            f'license = "{EXPECTED_LICENSE}"\n'
        ).encode("utf-8")
    if rel == "LICENSE":
        return load_validated_license_bytes("LICENSE", root=real_root)
    if rel in REQUIRED_LICENSE_PATHS:
        return load_validated_license_bytes(rel, root=real_root)
    if rel == "NOTICE":
        return (real_root / "NOTICE").read_bytes()
    if rel == "codec/json_schema_metaschema.mbt":
        return (real_root / "codec" / "json_schema_metaschema.mbt").read_bytes()
    if rel in ("README.md", "README.zh-CN.md"):
        return ("# CueSmith\n" + _synthetic_readme_legal_footer(version=eff_ver)).encode("utf-8")
    for (
        src_rel,
        header_only,
        markers,
        verbatim_lic_rel,
        _forbidden,
    ) in REQUIRED_SOURCE_ATTRIBUTIONS:
        if rel != src_rel:
            continue
        lines = [f"// {m}" for m in markers]
        if verbatim_lic_rel is not None:
            vtext = load_validated_license_text(verbatim_lic_rel, root=real_root)
            lines.append("//")
            for ln in vtext.splitlines():
                lines.append(f"// {ln}" if ln else "//")
        lines.append("let _synthetic_ok = 1")
        return ("\n".join(lines) + "\n").encode("utf-8")
    return b"ok\n"


def _synthetic_readme_legal_footer(*, version: str | None = None) -> str:
    urls = required_readme_license_urls(version)
    links = "\n".join(f"- [{url.rsplit('/', 1)[-1]}]({url})" for url in urls)
    return f"\n\n## License\n\n{links}\n"


SEMVER_RE = re.compile(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$")


def _audit_readme_content(
    readme_name: str,
    text: str,
    repo_root_for_links: Path | None,
    res: AuditSectionResult,
    *,
    expected_version: str | None,
    label: str = "",
) -> int:
    prefix = f"{label}: " if label else ""
    if not expected_version or not SEMVER_RE.match(expected_version):
        res.fail(
            f"{prefix}{readme_name}: missing or invalid expected version {expected_version!r} "
            "for tag-pinned legal link verification"
        )
        return 0
    eff_version = expected_version
    req_license_urls = required_readme_license_urls(eff_version)
    if not text.strip():
        res.fail(f"{prefix}{readme_name} is empty")
        return 0
    links = extract_markdown_links(text)
    if not links:
        res.fail(f"{prefix}{readme_name} contains no Markdown links")
    link_targets = {target for _, target in links}
    for req_url in req_license_urls:
        if req_url not in link_targets:
            res.fail(
                f"{prefix}{readme_name} missing required tag-pinned license/notice link: {req_url}"
            )
    for line_no, target in links:
        repo_match = re.fullmatch(
            r"https://(?:"
            r"github\.com/BigSaltyMan/cuesmith/blob/"
            r"|raw\.githubusercontent\.com/BigSaltyMan/cuesmith/"
            r")"
            r"([^?#]+?)/"
            r"(LICENSE|NOTICE|LICENSES/[^/?#]+)"
            r"(?:[?#].*)?",
            target,
        )
        if repo_match:
            required_tag = f"v{eff_version}"
            if repo_match.group(1) != required_tag:
                res.fail(
                    f"{prefix}{readme_name}:{line_no} has non-release legal link: {target}"
                )
        if not target:
            res.fail(f"{prefix}{readme_name}:{line_no} contains empty Markdown link target")
        elif target.startswith("#"):
            continue
        elif target.startswith(("https://", "http://")):
            if repo_root_for_links is not None:
                repo_prefix = "https://github.com/BigSaltyMan/cuesmith/"
                if target.startswith(repo_prefix):
                    rest = target[len(repo_prefix) :].split("#", 1)[0].split("?", 1)[0]
                    m_blob = re.match(r"^blob/([^/]+)/(.+)$", rest)
                    m_tree = re.match(r"^tree/([^/]+)/(.+)$", rest)
                    if m_blob:
                        rel = m_blob.group(2)
                        if rel and not (repo_root_for_links / rel).is_file():
                            res.fail(
                                f"{prefix}{readme_name}:{line_no} links to missing repo file: {target}"
                            )
                    elif m_tree:
                        rel = m_tree.group(2).rstrip("/")
                        if rel and not (repo_root_for_links / rel).is_dir():
                            res.fail(
                                f"{prefix}{readme_name}:{line_no} links to missing repo directory: {target}"
                            )
            continue
        else:
            res.fail(
                f"{prefix}{readme_name}:{line_no} contains non-absolute link {target!r} "
                "(mooncakes.io requires absolute https:// or http:// URLs)"
            )
    return len(links)


def audit_git_archive_tar(
    tar_bytes: bytes,
    res: AuditSectionResult,
    *,
    allow_dirty: bool = False,
    worktree_set: set[str] | None = None,
    head_committed_set: set[str] | None = None,
    worktree_root: Path | None = None,
    expected_notice_bytes: bytes | None = None,
    expected_version: str | None = None,
) -> list[str]:
    """Audit raw `git archive --format=tar` bytes for symlinks, required files, and hygiene."""
    with tempfile.TemporaryDirectory(prefix="cuesmith_git_archive_") as tmp:
        archive_dir = Path(tmp) / "head_src"
        archive_dir.mkdir(parents=True, exist_ok=True)
        try:
            head_files = safe_extract_tar(
                tar_bytes,
                archive_dir,
                res=res,
                label="git archive HEAD",
            )
        except Exception as exc:
            res.fail(f"failed to extract git archive HEAD: {exc}")
            return []

        head_set = set(head_files)
        res.details["head_archive_file_count"] = len(head_files)

        wt_set = worktree_set or set()
        committed_set = head_committed_set or set()
        for req in REQUIRED_GIT_ARCHIVE_FILES:
            if req in head_set:
                continue
            if allow_dirty and req in wt_set and req not in committed_set:
                res.warn(
                    f"required deliverable '{req}' is present in working tree but not yet committed to HEAD"
                )
            elif req in committed_set:
                res.fail(
                    f"missing required deliverable in git archive HEAD (tracked in HEAD but omitted from git archive): {req}"
                )
            else:
                res.fail(f"missing required deliverable in git archive HEAD: {req}")

        scan_files_for_hygiene(archive_dir, head_files, "git archive HEAD", res)
        legal_rel_paths = (
            "LICENSE",
            "NOTICE",
            *REQUIRED_LICENSE_PATHS,
            *(spec[0] for spec in REQUIRED_SOURCE_ATTRIBUTIONS),
        )
        for rel_path in legal_rel_paths:
            if rel_path not in head_set:
                continue
            head_res = AuditSectionResult(name=f"head_legal_{rel_path}")
            _verify_legal_payloads(
                "git archive HEAD",
                payloads={rel_path: (archive_dir / rel_path).read_bytes()},
                expected_notice_bytes=(
                    expected_notice_bytes if rel_path == "NOTICE" else None
                ),
                res=head_res,
            )
            if not head_res.errors:
                continue
            wt_ok = False
            if allow_dirty and worktree_root is not None:
                wt_file = worktree_root / rel_path
                if wt_file.is_file():
                    wt_res = AuditSectionResult(name=f"wt_legal_{rel_path}")
                    _verify_legal_payloads(
                        "working tree",
                        payloads={rel_path: wt_file.read_bytes()},
                        expected_notice_bytes=(
                            expected_notice_bytes if rel_path == "NOTICE" else None
                        ),
                        res=wt_res,
                    )
                    wt_ok = len(wt_res.errors) == 0
            for err in head_res.errors:
                if wt_ok:
                    res.warn(f"{err} (--allow-dirty: working tree passes)")
                else:
                    res.fail(err)

        head_archive_ver: str | None = None
        if "moon.mod" in head_set:
            parsed_head_mod = parse_moon_mod(archive_dir / "moon.mod")
            v_cand = parsed_head_mod.get("version", "")
            if SEMVER_RE.match(v_cand):
                head_archive_ver = v_cand
            else:
                res.fail(
                    f"git archive HEAD: moon.mod missing or invalid SemVer version: {v_cand!r}"
                )
        else:
            res.fail("git archive HEAD: missing moon.mod for archive version verification")

        if (
            head_archive_ver is not None
            and expected_version is not None
            and head_archive_ver != expected_version
        ):
            if allow_dirty:
                res.warn(
                    f"git archive HEAD moon.mod version {head_archive_ver!r} differs from "
                    f"working tree {expected_version!r} (--allow-dirty)"
                )
            else:
                res.fail(
                    f"git archive HEAD: moon.mod version {head_archive_ver!r} "
                    f"!= expected {expected_version!r}"
                )

        wt_archive_ver: str | None = expected_version
        if allow_dirty and worktree_root is not None and (worktree_root / "moon.mod").is_file():
            wt_v_cand = parse_moon_mod(worktree_root / "moon.mod").get("version", "")
            if SEMVER_RE.match(wt_v_cand):
                wt_archive_ver = wt_v_cand

        for readme_name in ("README.md", "README.zh-CN.md"):
            if readme_name not in head_set:
                continue
            head_rm_text = (archive_dir / readme_name).read_text(
                encoding="utf-8", errors="replace"
            )
            head_rm_res = AuditSectionResult(name=f"head_readme_{readme_name}")
            _audit_readme_content(
                readme_name,
                head_rm_text,
                archive_dir,
                head_rm_res,
                label="git archive HEAD",
                expected_version=head_archive_ver,
            )
            if not head_rm_res.errors:
                continue
            wt_rm_ok = False
            if allow_dirty and worktree_root is not None:
                wt_rm = worktree_root / readme_name
                if wt_rm.is_file():
                    wt_rm_res = AuditSectionResult(name=f"wt_readme_{readme_name}")
                    _audit_readme_content(
                        readme_name,
                        wt_rm.read_text(encoding="utf-8", errors="replace"),
                        worktree_root,
                        wt_rm_res,
                        expected_version=wt_archive_ver,
                    )
                    wt_rm_ok = len(wt_rm_res.errors) == 0
            for err in head_rm_res.errors:
                if wt_rm_ok:
                    res.warn(f"{err} (--allow-dirty: working tree passes)")
                else:
                    res.fail(err)
        return head_files


def audit_worktree_paths(
    root: Path,
    raw_git_paths: list[str],
    res: AuditSectionResult,
) -> list[str]:
    """Validate raw Git worktree paths (matching TAR/ZIP policy) and return regular files."""
    worktree_files: list[str] = []
    reported_symlinks: set[str] = set()
    for rel in sorted(set(raw_git_paths)):
        norm_rel, path_err = validate_archive_entry_path(rel, is_dir=rel.endswith("/"))
        if path_err is not None or norm_rel is None:
            res.fail(f"[working tree] unsafe Git entry path {rel!r}: {path_err}")
            continue
        if not norm_rel:
            continue
        sym_comp = find_symlink_component(root, norm_rel)
        if sym_comp is not None:
            if sym_comp not in reported_symlinks:
                res.fail(f"[working tree] forbidden symlink present: {sym_comp}")
                reported_symlinks.add(sym_comp)
            continue
        full = root / norm_rel
        try:
            st = full.lstat()
        except FileNotFoundError:
            # Tracked file deleted in dirty worktree.
            continue
        except OSError as exc:
            res.fail(f"[working tree] unable to stat path {norm_rel}: {exc}")
            continue
        if stat.S_ISLNK(st.st_mode):
            if norm_rel not in reported_symlinks:
                res.fail(f"[working tree] forbidden symlink present: {norm_rel}")
                reported_symlinks.add(norm_rel)
            continue
        if stat.S_ISDIR(st.st_mode):
            continue
        if not stat.S_ISREG(st.st_mode):
            res.fail(f"[working tree] forbidden non-regular file present: {norm_rel}")
            continue
        worktree_files.append(norm_rel)

    worktree_files.sort()
    return worktree_files


def audit_git_archive(root: Path, *, allow_dirty: bool) -> AuditSectionResult:
    res = AuditSectionResult(name="audit_1_git_clean_source_archive")

    status_proc = run_cmd(
        ["git", "status", "--porcelain", "-z"],
        cwd=root,
        binary=True,
    )
    if status_proc.returncode != 0:
        err_msg = status_proc.stderr.decode("utf-8", errors="replace").strip()
        res.fail(f"git status failed: {err_msg}")
        return res

    dirty_lines = parse_git_status_porcelain_z(status_proc.stdout)
    res.details["worktree_clean"] = len(dirty_lines) == 0
    if dirty_lines:
        if allow_dirty:
            res.warn(
                f"git worktree has {len(dirty_lines)} uncommitted/untracked entry(ies) "
                "(--allow-dirty enabled; auditing both HEAD archive and working tree)"
            )
        else:
            preview = "; ".join(dirty_lines[:10])
            suffix = f" (+{len(dirty_lines) - 10} more)" if len(dirty_lines) > 10 else ""
            res.fail(
                f"git worktree is dirty ({len(dirty_lines)} entries): {preview}{suffix}. "
                "Commit changes or pass --allow-dirty for local pre-commit checks."
            )

    arch_proc = run_cmd(["git", "archive", "--format=tar", "HEAD"], cwd=root, binary=True)
    if arch_proc.returncode != 0:
        err_msg = arch_proc.stderr.decode("utf-8", errors="replace").strip()
        res.fail(f"git archive HEAD failed: {err_msg}")
        return res

    head_tree_proc = run_cmd(
        ["git", "ls-tree", "-r", "--name-only", "-z", "HEAD"],
        cwd=root,
        binary=True,
    )
    if head_tree_proc.returncode != 0:
        err_msg = head_tree_proc.stderr.decode("utf-8", errors="replace").strip()
        res.fail(f"git ls-tree HEAD failed: {err_msg}")
        return res
    head_committed_set = set(parse_git_nul_paths(head_tree_proc.stdout))

    expected_notice_bytes: bytes | None = None
    notice_root_path = root / "NOTICE"
    if notice_root_path.is_file():
        expected_notice_bytes = notice_root_path.read_bytes()

    worktree_set: set[str] = set()
    worktree_files: list[str] = []
    if allow_dirty:
        ls_proc = run_cmd(
            ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
            cwd=root,
            binary=True,
        )
        if ls_proc.returncode != 0:
            err_msg = ls_proc.stderr.decode("utf-8", errors="replace").strip()
            res.fail(f"git ls-files failed: {err_msg}")
            return res

        worktree_files = audit_worktree_paths(root, parse_git_nul_paths(ls_proc.stdout), res)
        worktree_set = set(worktree_files)
        res.details["worktree_unignored_file_count"] = len(worktree_files)

    expected_version_from_root: str | None = None
    if (root / "moon.mod").is_file():
        root_ver_cand = parse_moon_mod(root / "moon.mod").get("version", "")
        if SEMVER_RE.match(root_ver_cand):
            expected_version_from_root = root_ver_cand

    audit_git_archive_tar(
        arch_proc.stdout,
        res,
        allow_dirty=allow_dirty,
        worktree_set=worktree_set,
        head_committed_set=head_committed_set,
        worktree_root=root if allow_dirty else None,
        expected_notice_bytes=expected_notice_bytes,
        expected_version=expected_version_from_root,
    )
    if allow_dirty and worktree_files:
        scan_files_for_hygiene(root, worktree_files, "working tree", res)

    return res


def parse_moon_package_list(stdout: str) -> list[str]:
    raw_lines = [ln.strip() for ln in stdout.splitlines() if ln.strip()]
    start_idx = 0
    for idx, line in enumerate(raw_lines):
        if line == "Check passed":
            start_idx = idx + 1
    end_idx = len(raw_lines)
    for idx in range(start_idx, len(raw_lines)):
        if raw_lines[idx].startswith("Package to "):
            end_idx = idx
            break
    files: list[str] = []
    for line in raw_lines[start_idx:end_idx]:
        if (
            line.startswith("Running ")
            or line.startswith("Finished.")
            or line.startswith("Package to ")
            or line.startswith("Warning:")
            or line.startswith("warning:")
        ):
            continue
        files.append(norm_rel_path(line))
    return sorted(files)


def build_consumer_main_mbt(expected_version: str) -> str:
    return f'''///|
fn assert_true(cond : Bool, msg : String) -> Unit {{
  if !cond {{
    abort("AUDIT_CONSUMER_FAIL: " + msg)
  }}
}}

///|
fn make_mem_io(
  files : Map[String, String],
  stdout_buf : StringBuilder,
  stderr_buf : StringBuilder,
) -> @cli.CliIo {{
  {{
    read_file: fn(path, limit) {{
      match files.get(path) {{
        None => Err(NotFound(path))
        Some(content) =>
          if content.length() > limit {{
            Err(TooLarge(content.length(), limit))
          }} else {{
            Ok(content)
          }}
      }}
    }},
    write_file_atomic: fn(path, content) {{
      files[path] = content
      Ok(())
    }},
    read_stdin: fn(_) {{ Ok("") }},
    write_stdout: fn(s) {{
      stdout_buf.write_string(s)
      Ok(())
    }},
    write_stderr: fn(s) {{
      stderr_buf.write_string(s)
      Ok(())
    }},
  }}
}}

///|
fn main {{
  // 1. @cuesmith.eval
  match @cuesmith.eval("a: 1 + 2\\nb: a * 3") {{
    Ok(v) => {{
      let rendered = @cuesmith.format_value(v)
      assert_true(rendered.contains("b: 9"), "eval rendered mismatch: " + rendered)
    }}
    Err(errs) => abort("eval failed: " + errs[0].format())
  }}

  // 2. @cuesmith.vet_json & @cuesmith.vet_yaml
  let schema =
    #|import (
    #|  "net"
    #|  "time"
    #|)
    #|#Svc: {{
    #|  host:    net.IPv4 | *"127.0.0.1"
    #|  port:    int & >=1 & <=65535
    #|  timeout: time.Duration | *"30s"
    #|}}
    #|svc: #Svc
  let valid_json = "{{\\"svc\\": {{\\"port\\": 8080}}}}"
  let invalid_json = "{{\\"svc\\": {{\\"port\\": 99999}}}}"
  let valid_yaml = "svc:\\n  host: 10.0.0.5\\n  port: 8443\\n  timeout: 1m\\n"

  match @cuesmith.vet_json(schema, valid_json) {{
    Ok(v) =>
      assert_true(
        @cuesmith.format_value(v).contains("8080"),
        "vet_json valid output missing port",
      )
    Err(errs) => abort("vet_json valid failed: " + errs[0].format())
  }}
  match @cuesmith.vet_json(schema, invalid_json) {{
    Ok(_) => abort("vet_json invalid unexpectedly passed")
    Err(errs) => assert_true(!errs.is_empty(), "vet_json invalid returned empty errs")
  }}
  match @cuesmith.vet_yaml(schema, valid_yaml) {{
    Ok(v) =>
      assert_true(
        @cuesmith.format_value(v).contains("8443"),
        "vet_yaml valid output missing port",
      )
    Err(errs) => abort("vet_yaml valid failed: " + errs[0].format())
  }}

  // 3. @cuesmith.export_json & @cuesmith.export_yaml
  let overlay = "svc: {{ port: 9000 }}"
  match @cuesmith.export_json([schema, overlay], indent=2) {{
    Ok(j) =>
      assert_true(
        j.contains("\\"port\\": 9000") && j.contains("\\"host\\": \\"127.0.0.1\\""),
        "export_json output mismatch: " + j,
      )
    Err(errs) => abort("export_json failed: " + errs[0].format())
  }}
  match @cuesmith.export_yaml([schema, overlay]) {{
    Ok(y) =>
      assert_true(
        y.contains("port: 9000") && y.contains("host: 127.0.0.1"),
        "export_yaml output mismatch: " + y,
      )
    Err(errs) => abort("export_yaml failed: " + errs[0].format())
  }}

  // 4. @cuesmith.format
  match @cuesmith.format("// comment\\na:1+2\\n") {{
    Ok(f) =>
      assert_true(
        f.contains("// comment") && f.contains("a: 1 + 2"),
        "format output mismatch: " + f,
      )
    Err(e) => abort("format failed: " + e.message())
  }}

  // 5. @cuesmith.import_json_schema & @cuesmith.export_json_schema
  let js_schema =
    #|{{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "required": ["name"],
    #|  "additionalProperties": false,
    #|  "properties": {{
    #|    "name": {{ "type": "string", "minLength": 2 }}
    #|  }}
    #|}}
  let imported_cue = match
    @cuesmith.import_json_schema(js_schema, def_name="#Item") {{
    Ok(cue_src) => cue_src
    Err(errs) => abort("import_json_schema failed: " + errs[0].format())
  }}
  assert_true(imported_cue.contains("#Item"), "imported CUE missing #Item")
  match @cuesmith.export_json_schema(imported_cue, def_name="#Item", indent=2) {{
    Ok(exported_js) =>
      assert_true(
        exported_js.contains("https://json-schema.org/draft/2020-12/schema") &&
        exported_js.contains("\\"minLength\\": 2"),
        "export_json_schema output mismatch: " + exported_js,
      )
    Err(errs) => abort("export_json_schema failed: " + errs[0].format())
  }}

  // 6. @cli.run_cli (version + vet valid + vet --json invalid)
  let files : Map[String, String] = Map([])
  files["schema.cue"] = schema
  files["valid.json"] = valid_json
  files["invalid.json"] = invalid_json

  let out_ver = StringBuilder()
  let err_ver = StringBuilder()
  let rc_ver = @cli.run_cli(
    ["version"],
    make_mem_io(files, out_ver, err_ver),
  )
  assert_true(rc_ver == 0, "cli version exit code != 0")
  assert_true(
    out_ver.to_string() == "cuesmith {expected_version}\\n",
    "cli version mismatch: " + out_ver.to_string(),
  )
  assert_true(err_ver.to_string().is_empty(), "cli version stderr non-empty")

  let out_ver_flag = StringBuilder()
  let err_ver_flag = StringBuilder()
  let rc_ver_flag = @cli.run_cli(
    ["--version"],
    make_mem_io(files, out_ver_flag, err_ver_flag),
  )
  assert_true(rc_ver_flag == 0, "cli --version exit code != 0")
  assert_true(
    out_ver_flag.to_string() == "cuesmith {expected_version}\\n",
    "cli --version mismatch: " + out_ver_flag.to_string(),
  )
  assert_true(err_ver_flag.to_string().is_empty(), "cli --version stderr non-empty")

  let out_ok = StringBuilder()
  let err_ok = StringBuilder()
  let rc_ok = @cli.run_cli(
    ["vet", "schema.cue", "valid.json"],
    make_mem_io(files, out_ok, err_ok),
  )
  assert_true(rc_ok == 0, "cli vet valid exit code != 0")
  assert_true(err_ok.to_string().is_empty(), "cli vet valid stderr non-empty")

  let out_bad = StringBuilder()
  let err_bad = StringBuilder()
  let rc_bad = @cli.run_cli(
    ["vet", "--json", "schema.cue", "invalid.json"],
    make_mem_io(files, out_bad, err_bad),
  )
  assert_true(rc_bad == 1, "cli vet invalid exit code != 1")
  assert_true(
    out_bad.to_string().contains("\\"ok\\":false"),
    "cli vet --json output mismatch: " + out_bad.to_string(),
  )

  // 7. @lsp.LspServer initialize round-trip + serverInfo.version parity
  let lsp = @lsp.LspServer::new()
  let lsp_resps = lsp.handle_json(
    "{{\\"jsonrpc\\":\\"2.0\\",\\"id\\":1,\\"method\\":\\"initialize\\",\\"params\\":{{}}}}",
  )
  assert_true(lsp_resps.length() == 1, "lsp initialize response count != 1")
  match @lsp.JsonValue::parse(lsp_resps[0]) {{
    Ok(resp_json) => {{
      let result = match resp_json.get("result") {{
        Some(v) => v
        None => abort("lsp initialize missing result: " + lsp_resps[0])
      }}
      let caps = match result.get("capabilities") {{
        Some(v) => v
        None => abort("lsp initialize missing capabilities: " + lsp_resps[0])
      }}
      assert_true(
        caps.get("hoverProvider") == Some(@lsp.JBool(true)),
        "lsp initialize missing hoverProvider: " + lsp_resps[0],
      )
      let info = match result.get("serverInfo") {{
        Some(v) => v
        None => abort("lsp initialize missing serverInfo: " + lsp_resps[0])
      }}
      assert_true(
        info.get("name") == Some(@lsp.JString("cuesmith-lsp")),
        "lsp serverInfo.name mismatch: " + lsp_resps[0],
      )
      assert_true(
        info.get("version") == Some(@lsp.JString("{expected_version}")),
        "lsp serverInfo.version mismatch: " + lsp_resps[0],
      )
    }}
    Err(e) => abort("lsp initialize invalid JSON: " + e)
  }}

  // 8. SARIF runs[].tool.driver.version parity via diff-schema --format sarif
  files["old.cue"] = "a: int\\n"
  files["new.cue"] = "a: int\\n"
  let out_sarif = StringBuilder()
  let err_sarif = StringBuilder()
  let rc_sarif = @cli.run_cli(
    ["diff-schema", "--format", "sarif", "old.cue", "new.cue"],
    make_mem_io(files, out_sarif, err_sarif),
  )
  assert_true(rc_sarif == 0, "cli diff-schema sarif exit code != 0")
  assert_true(err_sarif.to_string().is_empty(), "cli diff-schema sarif stderr non-empty")
  match @lsp.JsonValue::parse(out_sarif.to_string()) {{
    Ok(sarif_json) => {{
      let runs = match sarif_json.get("runs") {{
        Some(@lsp.JArray(arr)) if !arr.is_empty() => arr
        _ => abort("sarif missing runs[0]: " + out_sarif.to_string())
      }}
      let driver = match runs[0].get("tool") {{
        Some(tool) =>
          match tool.get("driver") {{
            Some(d) => d
            None => abort("sarif missing tool.driver")
          }}
        None => abort("sarif missing tool")
      }}
      assert_true(
        driver.get("name") == Some(@lsp.JString("CueSmith")),
        "sarif driver.name mismatch: " + out_sarif.to_string(),
      )
      assert_true(
        driver.get("version") == Some(@lsp.JString("{expected_version}")),
        "sarif driver.version mismatch: " + out_sarif.to_string(),
      )
    }}
    Err(e) => abort("sarif invalid JSON: " + e)
  }}

  println("AUDIT_CONSUMER_OK")
}}
'''


def audit_mooncakes_zip(
    zip_path: Path,
    *,
    listed_files: list[str] | None,
    res: AuditSectionResult,
    expected_notice_bytes: bytes | None = None,
    expected_version: str | None = None,
) -> list[str]:
    """Audit a Mooncakes package zip for symlinks, required regular files, hygiene, and UCD notice."""
    zip_entries = inspect_zip_regular_files(zip_path, res)
    zip_set = set(zip_entries)
    res.details["zip_entry_count"] = len(zip_entries)

    if listed_files is not None and set(listed_files) != zip_set:
        only_list = sorted(set(listed_files) - zip_set)
        only_zip = sorted(zip_set - set(listed_files))
        res.fail(
            f"moon package --list differs from actual zip entries "
            f"(only_in_list={only_list[:5]}, only_in_zip={only_zip[:5]})"
        )

    for req in REQUIRED_PKG_FILES:
        if req not in zip_set:
            res.fail(f"required file missing from Mooncakes zip: {req}")

    for entry in zip_entries:
        parts = Path(entry).parts
        for fdir in FORBIDDEN_PKG_DIRS:
            if fdir in parts:
                res.fail(f"forbidden directory '{fdir}/' leaked into Mooncakes zip: {entry}")
                break
        if entry in FORBIDDEN_PKG_EXACT:
            res.fail(f"forbidden file leaked into Mooncakes zip: {entry}")
        lower = entry.lower()
        for ext in FORBIDDEN_PKG_EXTS:
            if lower.endswith(ext):
                res.fail(f"forbidden extension '{ext}' leaked into Mooncakes zip: {entry}")
                break

    with zipfile.ZipFile(zip_path, "r") as zf:
        zip_legal_paths = (
            "LICENSE",
            "NOTICE",
            *REQUIRED_LICENSE_PATHS,
            *(spec[0] for spec in REQUIRED_SOURCE_ATTRIBUTIONS),
        )
        zip_payloads = {
            rel: zf.read(rel) for rel in zip_legal_paths if rel in zip_set
        }
        _verify_legal_payloads(
            "Mooncakes zip",
            payloads=zip_payloads,
            expected_notice_bytes=expected_notice_bytes,
            res=res,
        )
        zip_archive_ver: str | None = None
        if "moon.mod" in zip_set:
            zip_mod_text = zf.read("moon.mod").decode("utf-8", errors="replace")
            m_zv = re.search(r'^\s*version\s*=\s*"([^"]+)"', zip_mod_text, re.MULTILINE)
            if m_zv and SEMVER_RE.match(m_zv.group(1)):
                zip_archive_ver = m_zv.group(1)
            else:
                res.fail(
                    f"Mooncakes zip: moon.mod missing or invalid SemVer version: "
                    f"{(m_zv.group(1) if m_zv else '')!r}"
                )
        else:
            res.fail("Mooncakes zip: missing moon.mod for archive version verification")

        if (
            zip_archive_ver is not None
            and expected_version is not None
            and zip_archive_ver != expected_version
        ):
            res.fail(
                f"Mooncakes zip: moon.mod version {zip_archive_ver!r} "
                f"!= expected {expected_version!r}"
            )

        for readme_name in ("README.md", "README.zh-CN.md"):
            if readme_name in zip_set:
                _audit_readme_content(
                    readme_name,
                    zf.read(readme_name).decode("utf-8", errors="replace"),
                    None,
                    res,
                    label="Mooncakes zip",
                    expected_version=zip_archive_ver,
                )

    return zip_entries


def audit_mooncakes_package(
    root: Path,
    *,
    version: str,
    skip_consumer_tests: bool,
    allow_dirty: bool = False,
) -> AuditSectionResult:
    res = AuditSectionResult(name="audit_2_mooncakes_package")

    # Never touch or delete anything under <repo>/_build/publish; isolate all
    # `moon package` outputs inside a dedicated TemporaryDirectory via --target-dir.
    # In strict mode (`allow_dirty=False`), package from a fresh `git archive HEAD`
    # extraction so uncommitted or untracked working-tree files can never leak
    # into the audited Mooncakes ZIP.
    with tempfile.TemporaryDirectory(prefix="cuesmith_pkg_audit_") as tmp:
        tmp_path = Path(tmp)
        target_dir = tmp_path / "pkg_target"
        target_dir.mkdir(parents=True, exist_ok=True)
        expected_zip = target_dir / "publish" / f"BigSaltyMan-cuesmith-{version}.zip"

        if allow_dirty:
            pkg_root = root
            res.details["package_source"] = "working_tree_dirty_preview"
            expected_notice_bytes = (
                (root / "NOTICE").read_bytes() if (root / "NOTICE").is_file() else None
            )
        else:
            arch_proc = run_cmd(
                ["git", "archive", "--format=tar", "HEAD"],
                cwd=root,
                binary=True,
            )
            if arch_proc.returncode != 0:
                err_msg = arch_proc.stderr.decode("utf-8", errors="replace").strip()
                res.fail(f"git archive HEAD failed for Mooncakes packaging: {err_msg}")
                return res
            clean_src = tmp_path / "head_src"
            clean_src.mkdir(parents=True, exist_ok=True)
            try:
                head_files = safe_extract_tar(
                    arch_proc.stdout,
                    clean_src,
                    res=res,
                    label="git archive HEAD (moon package)",
                )
            except Exception as exc:
                res.fail(f"failed to extract git archive HEAD for Mooncakes packaging: {exc}")
                return res
            if not res.passed:
                return res
            if not (clean_src / "moon.mod").is_file():
                res.fail("git archive HEAD missing moon.mod for Mooncakes packaging")
                return res
            head_meta = parse_moon_mod(clean_src / "moon.mod")
            head_ver = head_meta.get("version", "")
            if head_ver != version:
                res.fail(
                    f"git archive HEAD moon.mod version {head_ver!r} != expected {version!r}"
                )
                return res
            pkg_root = clean_src
            res.details["package_source"] = "git_archive_head"
            res.details["head_extracted_file_count"] = len(head_files)
            expected_notice_bytes = (
                (clean_src / "NOTICE").read_bytes()
                if (clean_src / "NOTICE").is_file()
                else None
            )

        build_start = time.time()

        list_proc = run_cmd(
            ["moon", "package", "--list", "--target-dir", str(target_dir)],
            cwd=pkg_root,
        )
        if list_proc.returncode != 0:
            res.fail(
                f"moon package --list failed ({list_proc.returncode}):\n"
                f"{list_proc.stdout}\n{list_proc.stderr}"
            )
            return res
        listed_files = parse_moon_package_list(
            list_proc.stdout + "\n" + list_proc.stderr
        )
        res.details["package_list_count"] = len(listed_files)
        if not listed_files:
            res.fail(
                "moon package --list produced no file entries "
                f"(stdout={list_proc.stdout!r}, stderr={list_proc.stderr!r})"
            )

        # Ensure `moon package` (not `--list`) produces the zip inside our isolated temp dir.
        if expected_zip.exists():
            expected_zip.unlink()

        pkg_proc = run_cmd(
            ["moon", "package", "--target-dir", str(target_dir)],
            cwd=pkg_root,
        )
        if pkg_proc.returncode != 0:
            res.fail(
                f"moon package failed ({pkg_proc.returncode}):\n"
                f"{pkg_proc.stdout}\n{pkg_proc.stderr}"
            )
            return res

        if not expected_zip.is_file():
            res.fail(f"expected Mooncakes zip not produced at {expected_zip}")
            return res

        st = expected_zip.stat()
        if st.st_size == 0:
            res.fail(f"packaged zip archive is empty: {expected_zip}")
            return res
        if st.st_mtime + 2.0 < build_start:
            res.fail(
                f"packaged zip archive appears stale: mtime={st.st_mtime:.3f} < start={build_start:.3f}"
            )
            return res

        res.details["zip_path"] = str(expected_zip)
        res.details["zip_bytes"] = st.st_size
        res.details["isolated_target_dir"] = True

        audit_mooncakes_zip(
            expected_zip,
            listed_files=listed_files,
            res=res,
            expected_notice_bytes=expected_notice_bytes,
            expected_version=version,
        )

        if skip_consumer_tests:
            res.warn("isolated 3-target consumer verification skipped (--skip-consumer-tests)")
            res.details["consumer_targets_verified"] = []
            return res

        verified_targets: list[str] = []
        pkg_src = tmp_path / "pkg_src"
        consumer = tmp_path / "consumer"
        pkg_src.mkdir(parents=True, exist_ok=True)
        consumer.mkdir(parents=True, exist_ok=True)

        try:
            safe_extract_zip(expected_zip, pkg_src)
        except Exception as exc:
            res.fail(f"failed to unpack Mooncakes zip into isolated temp dir: {exc}")
            return res

        (consumer / "moon.work").write_text(
            'members = [\n  ".",\n  "../pkg_src",\n]\n',
            encoding="utf-8",
            newline="\n",
        )
        (consumer / "moon.mod").write_text(
            f'name = "audit/cuesmith_consumer"\n\n'
            f'version = "0.1.0"\n\n'
            f'import {{\n  "{EXPECTED_MODULE_NAME}@{version}",\n}}\n',
            encoding="utf-8",
            newline="\n",
        )
        (consumer / "moon.pkg").write_text(
            f'import {{\n'
            f'  "{EXPECTED_MODULE_NAME}",\n'
            f'  "{EXPECTED_MODULE_NAME}/cli",\n'
            f'  "{EXPECTED_MODULE_NAME}/lsp",\n'
            f'}}\n\n'
            f'pkgtype(kind: "executable")\n',
            encoding="utf-8",
            newline="\n",
        )
        (consumer / "main.mbt").write_text(
            build_consumer_main_mbt(version),
            encoding="utf-8",
            newline="\n",
        )

        for target in CONSUMER_TARGETS:
            chk = run_cmd(
                ["moon", "check", "--deny-warn", "--target", target, "."],
                cwd=consumer,
            )
            if chk.returncode != 0:
                res.fail(
                    f"isolated consumer `moon check --deny-warn --target {target} .` failed "
                    f"({chk.returncode}):\n{chk.stdout}\n{chk.stderr}"
                )
                continue

            run = run_cmd(
                ["moon", "run", "--target", target, "."],
                cwd=consumer,
            )
            if run.returncode != 0 or "AUDIT_CONSUMER_OK" not in run.stdout:
                res.fail(
                    f"isolated consumer `moon run --target {target} .` failed "
                    f"(rc={run.returncode}):\nSTDOUT:\n{run.stdout}\nSTDERR:\n{run.stderr}"
                )
                continue

            verified_targets.append(target)

        res.details["consumer_targets_verified"] = verified_targets
    return res


def _normalize_md_ref_label(label: str) -> str:
    return re.sub(r"\s+", " ", label.strip()).casefold()


def _inline_code_ranges(line: str) -> list[tuple[int, int]]:
    """Return [start, end) ranges of CommonMark inline backtick code spans on a line."""
    ranges: list[tuple[int, int]] = []
    n = len(line)
    i = 0
    while i < n:
        if line[i] == "\\":
            i += 2
            continue
        if line[i] != "`":
            i += 1
            continue
        start = i
        while i < n and line[i] == "`":
            i += 1
        tick_len = i - start
        j = i
        found_end = -1
        while j < n:
            if line[j] == "`":
                run_start = j
                while j < n and line[j] == "`":
                    j += 1
                if j - run_start == tick_len:
                    found_end = j
                    break
            else:
                j += 1
        if found_end != -1:
            ranges.append((start, found_end))
            i = found_end
    return ranges


def _pos_in_ranges(pos: int, ranges: list[tuple[int, int]]) -> bool:
    for start, end in ranges:
        if start <= pos < end:
            return True
    return False


def _overlaps_ranges(start: int, end: int, ranges: list[tuple[int, int]]) -> bool:
    for r_start, r_end in ranges:
        if start < r_end and r_start < end:
            return True
    return False


_BQ_MARKER_RE = re.compile(r"^ {0,3}>")


def _leading_indent_columns(line: str, base_col: int = 0) -> int:
    """Compute CommonMark leading indentation columns from `base_col` (4-col tab stops)."""
    col = base_col
    for ch in line:
        if ch == " ":
            col += 1
        elif ch == "\t":
            col += 4 - (col % 4)
        else:
            break
    return col - base_col


def _expand_sub4_leading_tabs(line: str, base_col: int = 0) -> str:
    """Expand leading tabs to spaces when total leading indent is `< 4` columns."""
    if "\t" not in line[:4]:
        return line
    if _leading_indent_columns(line, base_col=base_col) >= 4:
        return line
    col = base_col
    out: list[str] = []
    idx = 0
    n = len(line)
    while idx < n:
        ch = line[idx]
        if ch == " ":
            out.append(" ")
            col += 1
            idx += 1
        elif ch == "\t":
            step = 4 - (col % 4)
            out.append(" " * step)
            col += step
            idx += 1
        else:
            break
    return "".join(out) + line[idx:]


def _strip_blockquote_markers(
    line: str,
    *,
    max_depth: int | None = None,
    base_col: int = 0,
) -> tuple[int, str, int]:
    """Strip CommonMark blockquote prefixes (` {0,3}>[ ]?`), tracking display column."""
    depth = 0
    rest = line
    col = base_col
    while max_depth is None or depth < max_depth:
        if _leading_indent_columns(rest, base_col=col) >= 4:
            break
        rest_norm = _expand_sub4_leading_tabs(rest, base_col=col)
        m = _BQ_MARKER_RE.match(rest_norm)
        if not m:
            break
        depth += 1
        col_after_gt = col + m.end()
        after = rest_norm[m.end() :]
        if after.startswith(" "):
            rest = after[1:]
            col = col_after_gt + 1
        elif after.startswith("\t"):
            tab_cols = 4 - (col_after_gt % 4)
            rest = (" " * max(0, tab_cols - 1)) + after[1:]
            col = col_after_gt + 1
        else:
            rest = after
            col = col_after_gt
    return depth, rest, col


_LIST_MARKER_RE = re.compile(r"^( {0,3})([-+*]|\d{1,9}[.)])(?:([ \t]+)|$)")
_THEMATIC_BREAK_RE = re.compile(r"^ {0,3}(?:(\*[ \t]*){3,}|(-[ \t]*){3,}|(_[ \t]*){3,})$")


def _strip_indent_columns(line: str, cols: int, base_col: int = 0) -> str:
    """Strip up to `cols` display columns of leading spaces/tabs from `base_col`."""
    if cols <= 0:
        return line
    target_col = base_col + cols
    col = base_col
    idx = 0
    n = len(line)
    while idx < n and col < target_col:
        ch = line[idx]
        if ch == " ":
            col += 1
            idx += 1
        elif ch == "\t":
            tab_stop = col + (4 - (col % 4))
            if tab_stop <= target_col:
                col = tab_stop
                idx += 1
            else:
                return (" " * (tab_stop - target_col)) + line[idx + 1 :]
        else:
            break
    return line[idx:]


def _match_list_marker(line: str, base_col: int = 0) -> tuple[int, str] | None:
    """If `line` begins with a CommonMark list marker, return `(content_indent_delta, rest)`."""
    if _THEMATIC_BREAK_RE.match(line):
        return None
    m = _LIST_MARKER_RE.match(line)
    if not m:
        return None
    indent_cols = len(m.group(1))
    marker = m.group(2)
    ws = m.group(3) or ""
    after_ws = line[m.end() :]
    col = base_col + indent_cols + len(marker)
    ws_cols = 0
    for ch in ws:
        if ch == " ":
            ws_cols += 1
            col += 1
        elif ch == "\t":
            step = 4 - (col % 4)
            ws_cols += step
            col += step
    if not after_ws.strip() or ws_cols >= 5:
        content_delta = indent_cols + len(marker) + 1
    else:
        content_delta = indent_cols + len(marker) + max(1, ws_cols)
    # Strip the marker and up to `content_delta - (indent_cols + len(marker))` whitespace columns
    # while keeping any extra indentation beyond the item content column (e.g. indented code).
    extra_ws = max(0, ws_cols - (content_delta - indent_cols - len(marker)))
    rest = (" " * extra_ws) + after_ws
    return content_delta, rest


def extract_markdown_links(markdown_text: str) -> list[tuple[int, str]]:
    """Extract (line_number, target) pairs from inline, reference-style & HTML links outside code blocks."""
    raw_lines = markdown_text.splitlines()
    non_fenced_lines: list[tuple[int, str]] = []

    in_fence = False
    fence_char = ""
    fence_len = 0
    fence_container_depth = 0
    can_start_indented_code = True
    in_indented_code = False
    indented_code_container_depth = 0
    # Ordered active CommonMark container stack: ("bq", 1) or ("list", indent_cols).
    containers: list[tuple[str, int]] = []

    for line_no, raw_line in enumerate(raw_lines, start=1):
        # Match and peel currently open outer containers in exact nesting order
        # BEFORE checking fence closing, so list-nested blockquoted fences like
        # `10. item\n\n    > ```md\n    > [x](docs/x.md)\n    > ``` ` stay inside the fence.
        rest = raw_line
        cur_col = 0
        matched_count = 0
        fence_body: str | None = None
        if in_fence and fence_container_depth == 0:
            fence_body = rest

        for idx_c, (kind, val) in enumerate(containers):
            if kind == "bq":
                if not rest.strip() or _leading_indent_columns(rest, base_col=cur_col) >= 4:
                    break
                got_bq, after_bq, cur_col = _strip_blockquote_markers(
                    rest, max_depth=1, base_col=cur_col
                )
                if got_bq == 0:
                    break
                rest = after_bq
                matched_count += 1
            else:
                # List item continuation: blank lines keep list items open (but not inner blockquotes).
                if not rest.strip():
                    rest = ""
                    matched_count += 1
                elif _leading_indent_columns(rest, base_col=cur_col) >= val:
                    rest = _strip_indent_columns(rest, val, base_col=cur_col)
                    cur_col += val
                    matched_count += 1
                else:
                    break
            if in_fence and matched_count == fence_container_depth:
                fence_body = rest

        if in_fence:
            if matched_count < fence_container_depth:
                # An enclosing blockquote or list item closed, implicitly closing the fence.
                in_fence = False
                can_start_indented_code = True
                in_indented_code = False
                containers = containers[:matched_count]
            else:
                body_for_close = fence_body if fence_body is not None else rest
                fence_close = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", body_for_close)
                if (
                    fence_close
                    and fence_close.group(1)[0] == fence_char
                    and len(fence_close.group(1)) >= fence_len
                    and not fence_close.group(2).strip()
                ):
                    in_fence = False
                    can_start_indented_code = True
                    in_indented_code = False
                continue

        containers = containers[:matched_count]

        if not rest.strip():
            can_start_indented_code = True
            if in_indented_code and matched_count < indented_code_container_depth:
                in_indented_code = False
            continue

        line_is_indented = _leading_indent_columns(rest, base_col=cur_col) >= 4
        if in_indented_code:
            if matched_count >= indented_code_container_depth and line_is_indented:
                continue
            in_indented_code = False

        if line_is_indented and can_start_indented_code:
            in_indented_code = True
            indented_code_container_depth = matched_count
            continue

        # Peel any newly opened blockquotes and/or list markers on this line.
        peeled_new_container = False
        while _leading_indent_columns(rest, base_col=cur_col) < 4:
            got_bq, after_bq, next_col = _strip_blockquote_markers(
                rest, max_depth=1, base_col=cur_col
            )
            if got_bq > 0:
                containers.append(("bq", 1))
                rest = after_bq
                cur_col = next_col
                peeled_new_container = True
                if not rest.strip():
                    break
                continue
            lm = _match_list_marker(_expand_sub4_leading_tabs(rest, base_col=cur_col), base_col=cur_col)
            if lm is not None:
                delta, after_lm = lm
                containers.append(("list", delta))
                rest = after_lm
                cur_col += delta
                peeled_new_container = True
                if not rest.strip():
                    break
                continue
            break

        if not rest.strip():
            can_start_indented_code = True
            continue

        if peeled_new_container and _leading_indent_columns(rest, base_col=cur_col) >= 4:
            in_indented_code = True
            indented_code_container_depth = len(containers)
            continue

        fence_open = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", rest)
        if fence_open:
            seq = fence_open.group(1)
            fence_info = fence_open.group(2)
            if seq[0] == "`" and "`" in fence_info:
                # CommonMark: backtick fence info strings cannot contain backticks.
                non_fenced_lines.append((line_no, rest))
                can_start_indented_code = False
            else:
                in_fence = True
                fence_char = seq[0]
                fence_len = len(seq)
                fence_container_depth = len(containers)
                can_start_indented_code = False
                in_indented_code = False
            continue

        can_start_indented_code = False
        non_fenced_lines.append((line_no, rest))

    # Pass 1: Collect reference-style link definitions outside code blocks.
    ref_def_re = re.compile(
        r"^ {0,3}\[((?:\\.|[^\[\]])+)\]:[ \t]*(?:<([^>\n]*)>|([^>\s]+))"
    )
    ref_def_empty_re = re.compile(r"^ {0,3}\[((?:\\.|[^\[\]])+)\]:[ \t]*$")
    ref_next_dest_re = re.compile(r"^[ \t]*(?:<([^>\n]*)>|([^>\s]+))")

    ref_defs: dict[str, str] = {}
    links: list[tuple[int, str]] = []
    def_lines: set[int] = set()

    idx = 0
    while idx < len(non_fenced_lines):
        line_no, raw_line = non_fenced_lines[idx]
        m = ref_def_re.match(raw_line)
        if m:
            label = _normalize_md_ref_label(m.group(1))
            target = (m.group(2) if m.group(2) is not None else m.group(3)).strip()
            if label not in ref_defs:
                ref_defs[label] = target
            links.append((line_no, target))
            def_lines.add(line_no)
            idx += 1
            continue

        m_empty = ref_def_empty_re.match(raw_line)
        if m_empty and idx + 1 < len(non_fenced_lines):
            next_line_no, next_line = non_fenced_lines[idx + 1]
            if next_line_no == line_no + 1 and next_line.strip():
                m_dest = ref_next_dest_re.match(next_line)
                if m_dest:
                    label = _normalize_md_ref_label(m_empty.group(1))
                    target = (
                        m_dest.group(1) if m_dest.group(1) is not None else m_dest.group(2)
                    ).strip()
                    if label not in ref_defs:
                        ref_defs[label] = target
                    links.append((next_line_no, target))
                    def_lines.add(line_no)
                    def_lines.add(next_line_no)
                    idx += 2
                    continue
        idx += 1

    # Pass 2: Extract inline links, reference link usages ([label][ref], [ref][], [ref]), & HTML links.
    md_inline_re = re.compile(r"!?\[(?:\\.|[^\[\]])*\]\(([^)\n]*)\)")
    md_ref_usage_re = re.compile(r"!?\[((?:\\.|[^\[\]])*)\]\[((?:\\.|[^\[\]])*)\]")
    md_shortcut_re = re.compile(r"!?\[((?:\\.|[^\[\]])+)\]")
    html_link_re = re.compile(
        r"""<(?:a|img)\b[^>]*?\b(?:href|src)\s*=\s*["']([^"']+)["']""",
        re.IGNORECASE,
    )

    for line_no, raw_line in non_fenced_lines:
        if line_no in def_lines:
            continue

        code_ranges = _inline_code_ranges(raw_line)
        consumed_spans: list[tuple[int, int]] = []

        for m in md_inline_re.finditer(raw_line):
            bracket_pos = m.start() + (1 if raw_line[m.start()] == "!" else 0)
            paren_pos = raw_line.rfind("](", m.start(), m.end())
            if _pos_in_ranges(bracket_pos, code_ranges) or (
                paren_pos != -1 and _pos_in_ranges(paren_pos, code_ranges)
            ):
                continue
            raw_target = m.group(1).strip()
            if raw_target.startswith("<") and ">" in raw_target:
                target = raw_target[1 : raw_target.index(">")].strip()
            else:
                target = raw_target.split(None, 1)[0] if raw_target else ""
            links.append((line_no, target))
            consumed_spans.append((m.start(), m.end()))

        for m in md_ref_usage_re.finditer(raw_line):
            if _overlaps_ranges(m.start(), m.end(), consumed_spans):
                continue
            bracket_pos = m.start() + (1 if raw_line[m.start()] == "!" else 0)
            mid_pos = raw_line.find("][", bracket_pos, m.end())
            if (
                _pos_in_ranges(bracket_pos, code_ranges)
                or (mid_pos != -1 and _pos_in_ranges(mid_pos, code_ranges))
                or _pos_in_ranges(m.end() - 1, code_ranges)
            ):
                continue
            text_part = m.group(1)
            ref_part = m.group(2)
            lookup_key = _normalize_md_ref_label(ref_part if ref_part.strip() else text_part)
            if lookup_key in ref_defs:
                links.append((line_no, ref_defs[lookup_key]))
                consumed_spans.append((m.start(), m.end()))

        if ref_defs:
            for m in md_shortcut_re.finditer(raw_line):
                if _overlaps_ranges(m.start(), m.end(), consumed_spans):
                    continue
                bracket_pos = m.start() + (1 if raw_line[m.start()] == "!" else 0)
                if _pos_in_ranges(bracket_pos, code_ranges) or _pos_in_ranges(
                    m.end() - 1, code_ranges
                ):
                    continue
                if m.end() < len(raw_line) and raw_line[m.end()] in ("(", "[", ":"):
                    continue
                if m.start() > 0 and raw_line[m.start() - 1] == "]":
                    continue
                lookup_key = _normalize_md_ref_label(m.group(1))
                if lookup_key in ref_defs:
                    links.append((line_no, ref_defs[lookup_key]))
                    consumed_spans.append((m.start(), m.end()))

        for m in html_link_re.finditer(raw_line):
            if _pos_in_ranges(m.start(), code_ranges):
                continue
            links.append((line_no, m.group(1).strip()))

    links.sort(key=lambda item: item[0])
    return links


def audit_metadata_and_links(root: Path) -> tuple[AuditSectionResult, str]:
    res = AuditSectionResult(name="audit_3_metadata_license_links")

    moon_mod_path = root / "moon.mod"
    if not moon_mod_path.is_file():
        res.fail("missing moon.mod")
        return res, ""

    meta = parse_moon_mod(moon_mod_path)
    name = meta.get("name", "")
    version = meta.get("version", "")
    license_id = meta.get("license", "")
    res.details["moon_mod"] = {
        "name": name,
        "version": version,
        "license": license_id,
    }

    if name != EXPECTED_MODULE_NAME:
        res.fail(f"moon.mod name mismatch: expected {EXPECTED_MODULE_NAME!r}, got {name!r}")
    if license_id != EXPECTED_LICENSE:
        res.fail(f"moon.mod license mismatch: expected {EXPECTED_LICENSE!r}, got {license_id!r}")
    if not re.match(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$", version):
        res.fail(f"moon.mod version is not valid SemVer: {version!r}")

    version_sites_verified: list[str] = []

    cli_path = root / "cli" / "cli.mbt"
    if not cli_path.is_file():
        res.fail("missing cli/cli.mbt")
    else:
        cli_text = cli_path.read_text(encoding="utf-8")
        cli_matches = re.findall(r'"cuesmith ([^\\"\n]+)\\n"', cli_text)
        if not cli_matches or any(m != version for m in cli_matches):
            res.fail(
                f"cli/cli.mbt version string does not match moon.mod version {version!r} "
                f"(found {cli_matches!r})"
            )
        else:
            version_sites_verified.append("cli/cli.mbt")

    cli_test_path = root / "cli" / "cli_test.mbt"
    if not cli_test_path.is_file():
        res.fail("missing cli/cli_test.mbt")
    else:
        cli_test_text = cli_test_path.read_text(encoding="utf-8")
        cli_test_matches = re.findall(
            r'assert_eq\([^\n]*,\s*"cuesmith ([^\\"\n]+)\\n"\)',
            cli_test_text,
        )
        if len(cli_test_matches) < 2 or any(m != version for m in cli_test_matches):
            res.fail(
                f"cli/cli_test.mbt version assertions do not match moon.mod version {version!r} "
                f"(found {cli_test_matches!r})"
            )
        else:
            version_sites_verified.append("cli/cli_test.mbt")

    compat_path = root / "compat" / "compat.mbt"
    if not compat_path.is_file():
        res.fail("missing compat/compat.mbt")
    else:
        compat_text = compat_path.read_text(encoding="utf-8")
        sarif_m = re.search(
            r'write_json_string\(w,\s*"name"\).*?write_json_string\(w,\s*"CueSmith"\).*?'
            r'write_json_string\(w,\s*"version"\).*?write_json_string\(w,\s*"([^"]+)"\)',
            compat_text,
            re.DOTALL,
        )
        if not sarif_m or sarif_m.group(1) != version:
            found_sarif = sarif_m.group(1) if sarif_m else None
            res.fail(
                f"compat/compat.mbt SARIF driver version does not match moon.mod version {version!r} "
                f"(found {found_sarif!r})"
            )
        else:
            version_sites_verified.append("compat/compat.mbt")

    lsp_server_path = root / "lsp" / "server.mbt"
    if not lsp_server_path.is_file():
        res.fail("missing lsp/server.mbt")
    else:
        lsp_text = lsp_server_path.read_text(encoding="utf-8")
        lsp_m = re.search(
            r'"serverInfo"\s*,\s*JsonValue::obj\(\[\s*'
            r'\(\s*"name"\s*,\s*JString\("cuesmith-lsp"\)\s*\)\s*,\s*'
            r'\(\s*"version"\s*,\s*JString\("([^"]+)"\)\s*\)',
            lsp_text,
            re.DOTALL,
        )
        if not lsp_m or lsp_m.group(1) != version:
            found_lsp = lsp_m.group(1) if lsp_m else None
            res.fail(
                f"lsp/server.mbt serverInfo.version does not match moon.mod version {version!r} "
                f"(found {found_lsp!r})"
            )
        else:
            version_sites_verified.append("lsp/server.mbt")

    for ex_name in ("basic-vet", "lib-modsys-graph", "lib-schema-diff"):
        ex_rel = f"examples/{ex_name}/moon.mod"
        ex_mod_path = root / "examples" / ex_name / "moon.mod"
        if not ex_mod_path.is_file():
            res.fail(f"missing {ex_rel}")
        else:
            ex_text = ex_mod_path.read_text(encoding="utf-8")
            ex_m = re.search(r'"BigSaltyMan/cuesmith@([^"]+)"', ex_text)
            if not ex_m or ex_m.group(1) != version:
                found_ex = ex_m.group(1) if ex_m else None
                res.fail(
                    f"{ex_rel} dependency version does not match moon.mod version {version!r} "
                    f"(found {found_ex!r})"
                )
            else:
                version_sites_verified.append(ex_rel)

    cli_e2e_path = root / "scripts" / "test_cli_native.py"
    if not cli_e2e_path.is_file():
        res.fail("missing scripts/test_cli_native.py")
    else:
        cli_e2e_text = cli_e2e_path.read_text(encoding="utf-8")
        e2e_m = re.search(
            r'assert\s+p\.stdout\s*==\s*b"cuesmith ([^\\"\n]+)\\n"',
            cli_e2e_text,
        )
        if not e2e_m or e2e_m.group(1) != version:
            found_e2e = e2e_m.group(1) if e2e_m else None
            res.fail(
                f"scripts/test_cli_native.py version check does not match moon.mod version {version!r} "
                f"(found {found_e2e!r})"
            )
        else:
            version_sites_verified.append("scripts/test_cli_native.py")

    changelog_path = root / "CHANGELOG.md"
    if not changelog_path.is_file():
        res.fail("missing CHANGELOG.md")
    else:
        changelog_text = changelog_path.read_text(encoding="utf-8")
        headings = re.findall(r"^##\s+\[([^\]]+)\]", changelog_text, re.MULTILINE)
        if not headings or headings[0] != version:
            res.fail(
                f"CHANGELOG.md latest version section heading must be '## [{version}]' "
                f"(found {headings[0]!r})" if headings else
                f"CHANGELOG.md missing version section heading '## [{version}]'"
            )
        else:
            version_sites_verified.append("CHANGELOG.md")

    res.details["version_sites_verified"] = version_sites_verified

    license_path = root / "LICENSE"
    licenses_dir = root / "LICENSES"
    notice_path = root / "NOTICE"
    if not license_path.is_file():
        res.fail("missing LICENSE")
    for rel_lic, _, _ in REQUIRED_LICENSE_FILES:
        if not (root / rel_lic).is_file():
            res.fail(f"missing {rel_lic}")
    if licenses_dir.is_dir():
        expected_lic_set = {rel_lic for rel_lic, _, _ in REQUIRED_LICENSE_FILES}
        for p in sorted(licenses_dir.iterdir()):
            if p.is_file() and f"LICENSES/{p.name}" not in expected_lic_set:
                res.fail(f"untracked/unaudited license file in LICENSES/: LICENSES/{p.name}")
    if not notice_path.is_file():
        res.fail("missing NOTICE")
    wt_legal_paths = (
        "LICENSE",
        "NOTICE",
        *REQUIRED_LICENSE_PATHS,
        *(spec[0] for spec in REQUIRED_SOURCE_ATTRIBUTIONS),
    )
    for rel in wt_legal_paths:
        path = root / rel
        if path.is_symlink() or not path.is_file():
            res.fail(f"missing or invalid working-tree legal/source file: {rel}")
    wt_payloads = {
        rel: (root / rel).read_bytes()
        for rel in wt_legal_paths
        if (root / rel).is_file()
    }
    _verify_legal_payloads(
        "working tree",
        payloads=wt_payloads,
        res=res,
    )

    readme_link_counts: dict[str, int] = {}
    for readme_name in ("README.md", "README.zh-CN.md"):
        readme_path = root / readme_name
        if not readme_path.is_file():
            res.fail(f"missing {readme_name}")
            continue
        text = readme_path.read_text(encoding="utf-8")
        readme_link_counts[readme_name] = _audit_readme_content(
            readme_name,
            text,
            root,
            res,
            expected_version=version,
        )

    res.details["readme_link_counts"] = readme_link_counts
    return res, version


def snapshot_mbti_files(root: Path) -> dict[str, str]:
    snap: dict[str, str] = {}
    for path in sorted(root.rglob("*.mbti")):
        rel = norm_rel_path(str(path.relative_to(root)))
        parts = Path(rel).parts
        if any(p in ("_build", "target", ".git", ".mooncakes") for p in parts):
            continue
        snap[rel] = hashlib.sha256(path.read_bytes()).hexdigest()
    return snap


def audit_fmt_and_mbti_drift(root: Path, *, allow_dirty: bool) -> AuditSectionResult:
    res = AuditSectionResult(name="audit_4_fmt_and_mbti_drift")

    fmt_proc = run_cmd(["moon", "fmt", "--check"], cwd=root)
    if fmt_proc.returncode != 0:
        res.fail(
            f"moon fmt --check failed ({fmt_proc.returncode}):\n"
            f"{fmt_proc.stdout}\n{fmt_proc.stderr}"
        )

    before_snap = snapshot_mbti_files(root)
    info_proc = run_cmd(["moon", "info", "--frozen"], cwd=root)
    if info_proc.returncode != 0:
        res.fail(
            f"moon info --frozen failed ({info_proc.returncode}):\n"
            f"{info_proc.stdout}\n{info_proc.stderr}"
        )
        return res
    after_snap = snapshot_mbti_files(root)
    res.details["mbti_files"] = sorted(after_snap.keys())

    for expected_mbti in EXPECTED_MBTI_FILES:
        if expected_mbti not in after_snap:
            res.fail(f"missing expected .mbti baseline file: {expected_mbti}")

    if before_snap != after_snap:
        added = sorted(set(after_snap) - set(before_snap))
        removed = sorted(set(before_snap) - set(after_snap))
        changed = sorted(
            k for k in (set(before_snap) & set(after_snap)) if before_snap[k] != after_snap[k]
        )
        res.fail(
            f"`moon info --frozen` modified .mbti files (added={added}, removed={removed}, changed={changed})"
        )

    diff_proc = run_cmd(["git", "diff", "--exit-code", "HEAD", "--", "*.mbti"], cwd=root)
    untracked_proc = run_cmd(
        ["git", "ls-files", "--others", "--exclude-standard", "-z", "--", "*.mbti"],
        cwd=root,
        binary=True,
    )
    if untracked_proc.returncode != 0:
        err_msg = untracked_proc.stderr.decode("utf-8", errors="replace").strip()
        res.fail(f"git ls-files for untracked *.mbti failed: {err_msg}")
        untracked_mbti: list[str] = []
    else:
        untracked_mbti = sorted(set(parse_git_nul_paths(untracked_proc.stdout)))

    if diff_proc.returncode != 0:
        if allow_dirty:
            res.warn("tracked *.mbti files have uncommitted git diff (--allow-dirty)")
        else:
            res.fail(
                "public interface drift detected (`git diff --exit-code HEAD -- '*.mbti'` failed):\n"
                + diff_proc.stdout[:2000]
            )

    if untracked_mbti:
        if allow_dirty:
            res.warn(
                f"untracked *.mbti files present (--allow-dirty): {', '.join(untracked_mbti)}"
            )
        else:
            res.fail(
                f"untracked *.mbti files not committed to git: {', '.join(untracked_mbti)}"
            )

    return res


def _build_synthetic_tar(
    entries: list[tuple[str, bytes | None, int, str]],
) -> bytes:
    """Create an in-memory TAR archive from (name, payload_or_None, tar_type, linkname) tuples."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:") as tf:
        for name, payload, tar_type, linkname in entries:
            info = tarfile.TarInfo(name=name)
            info.type = tar_type
            if tar_type in (tarfile.SYMTYPE, tarfile.LNKTYPE):
                info.linkname = linkname
                info.size = 0
                tf.addfile(info)
            else:
                data = payload or b""
                info.size = len(data)
                tf.addfile(info, io.BytesIO(data))
    return buf.getvalue()


def audit_remote_release_urls(root: Path, version: str) -> AuditSectionResult:
    """Verify published raw GitHub tag URLs for LICENSE, NOTICE, and LICENSES/*.txt match local bytes."""
    res = AuditSectionResult(name="audit_5_remote_tag_legal_urls")
    tag = f"v{version}"
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?", tag):
        res.fail(f"invalid remote audit tag: {tag!r}")
        return res

    try:
        head = subprocess.run(
            ["git", "rev-parse", "--verify", "HEAD"],
            cwd=root,
            capture_output=True,
            text=True,
            check=True,
            timeout=15,
        ).stdout.strip()

        remote = subprocess.run(
            [
                "git",
                "ls-remote",
                "--tags",
                "https://github.com/BigSaltyMan/cuesmith.git",
                f"refs/tags/{tag}",
                f"refs/tags/{tag}^{{}}",
            ],
            cwd=root,
            capture_output=True,
            text=True,
            check=True,
            timeout=30,
            env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
        )
        refs = {}
        for line in remote.stdout.splitlines():
            sha, ref = line.split("\t", 1)
            refs[ref] = sha

        direct = f"refs/tags/{tag}"
        if direct not in refs:
            res.fail(f"remote tag does not exist: {tag}")
            return res

        remote_commit = refs.get(direct + "^{}", refs[direct])
        if remote_commit != head:
            res.fail(f"remote tag commit {remote_commit} differs from HEAD {head}")
            return res

        res.details["remote_commit"] = remote_commit
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        res.fail(f"cannot resolve remote tag {tag}: {exc}")
        return res

    checked: list[str] = []
    for rel in ("LICENSE", "NOTICE", *REQUIRED_LICENSE_PATHS):
        local_bytes = (root / rel).read_bytes()
        raw_url = f"https://raw.githubusercontent.com/BigSaltyMan/cuesmith/{remote_commit}/{rel}"
        try:
            req = urllib.request.Request(raw_url, headers={"User-Agent": "cuesmith-release-audit/1.0"})
            with urllib.request.urlopen(req, timeout=20) as resp:
                if resp.status != 200:
                    res.fail(f"remote tag URL returned HTTP {resp.status}: {raw_url}")
                    continue
                remote_bytes = resp.read(len(local_bytes) + 1)
        except Exception as exc:
            res.fail(f"failed to fetch remote tag URL {raw_url}: {exc}")
            continue
        if hashlib.sha256(remote_bytes).hexdigest() != hashlib.sha256(local_bytes).hexdigest():
            res.fail(
                f"remote tag payload mismatch for {raw_url}: "
                f"remote sha256={hashlib.sha256(remote_bytes).hexdigest()} != "
                f"local sha256={hashlib.sha256(local_bytes).hexdigest()}"
            )
            continue
        checked.append(rel)
    res.details["tag"] = tag
    res.details["verified_files"] = checked
    return res


def _create_minimal_audit3_repo(
    root: Path,
    readme_en: str,
    readme_zh: str,
    *,
    version: str | None = None,
) -> None:
    rel_ver = version or read_release_version(repo_root())
    (root / "moon.mod").write_text(
        f'name = "{EXPECTED_MODULE_NAME}"\nversion = "{rel_ver}"\nlicense = "{EXPECTED_LICENSE}"\n',
        encoding="utf-8",
        newline="\n",
    )
    (root / "cli").mkdir(parents=True, exist_ok=True)
    (root / "cli" / "cli.mbt").write_text(
        f'const VERSION = "cuesmith {rel_ver}\\n"\n',
        encoding="utf-8",
        newline="\n",
    )
    (root / "compat").mkdir(parents=True, exist_ok=True)
    (root / "compat" / "compat.mbt").write_text(
        'fn sarif(w : StringBuilder) -> Unit {\n'
        '  write_json_string(w, "name")\n'
        '  write_json_string(w, "CueSmith")\n'
        '  write_json_string(w, "version")\n'
        f'  write_json_string(w, "{rel_ver}")\n'
        '}\n',
        encoding="utf-8",
        newline="\n",
    )
    (root / "lsp").mkdir(parents=True, exist_ok=True)
    (root / "lsp" / "server.mbt").write_text(
        'fn init_info() -> JsonValue {\n'
        '  JsonValue::obj([\n'
        '    (\n'
        '      "serverInfo",\n'
        '      JsonValue::obj([\n'
        '        ("name", JString("cuesmith-lsp")),\n'
        f'        ("version", JString("{rel_ver}")),\n'
        '      ]),\n'
        '    ),\n'
        '  ])\n'
        '}\n',
        encoding="utf-8",
        newline="\n",
    )
    for ex_name in ("basic-vet", "lib-modsys-graph", "lib-schema-diff"):
        ex_pkg_name = ex_name.replace("-", "_")
        (root / "examples" / ex_name).mkdir(parents=True, exist_ok=True)
        (root / "examples" / ex_name / "moon.mod").write_text(
            f'name = "example/{ex_pkg_name}"\nversion = "0.1.0"\n'
            f'import {{\n  "BigSaltyMan/cuesmith@{rel_ver}",\n}}\n',
            encoding="utf-8",
            newline="\n",
        )
    (root / "CHANGELOG.md").write_text(
        f"## [{rel_ver}] - Unreleased\n", encoding="utf-8", newline="\n"
    )
    (root / "LICENSE").write_bytes(_synthetic_legal_file_bytes("LICENSE"))
    (root / "LICENSES").mkdir(parents=True, exist_ok=True)
    for rel_lic, _, _ in REQUIRED_LICENSE_FILES:
        (root / rel_lic).write_bytes(_synthetic_legal_file_bytes(rel_lic))
    (root / "NOTICE").write_bytes(_synthetic_legal_file_bytes("NOTICE"))
    for src_rel, *_ in REQUIRED_SOURCE_ATTRIBUTIONS:
        dest = root / src_rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        payload = _synthetic_legal_file_bytes(src_rel)
        if src_rel == "cli/cli_test.mbt":
            payload += (
                f'assert_eq(env1.stdout.to_string(), "cuesmith {rel_ver}\\n")\n'
                f'assert_eq(env2.stdout.to_string(), "cuesmith {rel_ver}\\n")\n'
            ).encode("utf-8")
        elif src_rel == "scripts/test_cli_native.py":
            payload += (
                f'assert p.stdout == b"cuesmith {rel_ver}\\n", p.stdout\n'
            ).encode("utf-8")
        dest.write_bytes(payload)
    (root / "docs").mkdir(parents=True, exist_ok=True)
    (root / "docs" / "cli.md").write_text("# CLI\n", encoding="utf-8", newline="\n")
    (root / "README.md").write_text(readme_en, encoding="utf-8", newline="\n")
    (root / "README.zh-CN.md").write_text(readme_zh, encoding="utf-8", newline="\n")


def run_self_tests(*, json_output: bool = False) -> int:
    """Run built-in unit/regression tests for release_audit.py security & hygiene invariants."""
    t0 = time.monotonic()
    cases: list[AuditSectionResult] = []

    # Self-test 1: Pre-existing _build/publish/ ZIP preserved untouched when moon package fails or runs isolated
    st1 = AuditSectionResult(name="self_test_1_isolated_moon_package_preserves_old_zip")
    sentinel_bytes = b"PREEXISTING_USER_ZIP_SENTINEL_V010"
    try:
        # 1a: Failing `moon package` leaves pre-existing ZIP untouched.
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_pkg_fail_") as tmp:
            fake_repo = Path(tmp)
            (fake_repo / "moon.mod").write_text("not valid moon.mod {{{\n", encoding="utf-8")
            old_zip = fake_repo / "_build" / "publish" / "BigSaltyMan-cuesmith-0.1.0.zip"
            old_zip.parent.mkdir(parents=True, exist_ok=True)
            old_zip.write_bytes(sentinel_bytes)

            r_fail = audit_mooncakes_package(
                fake_repo,
                version="0.1.0",
                skip_consumer_tests=True,
                allow_dirty=True,
            )
            if r_fail.passed:
                st1.fail("expected audit_mooncakes_package to fail on invalid moon.mod")
            if not old_zip.is_file() or old_zip.read_bytes() != sentinel_bytes:
                st1.fail("pre-existing _build/publish ZIP was modified or deleted on moon package failure")

        # 1b: Succeeding `moon package --target-dir <isolated_tmp>` leaves pre-existing ZIP untouched.
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_pkg_ok_") as tmp:
            tiny_repo = Path(tmp)
            (tiny_repo / "moon.mod").write_text(
                f'name = "{EXPECTED_MODULE_NAME}"\n'
                'version = "0.1.0"\n'
                f'license = "{EXPECTED_LICENSE}"\n',
                encoding="utf-8",
                newline="\n",
            )
            (tiny_repo / "moon.pkg").write_text("", encoding="utf-8", newline="\n")
            (tiny_repo / "lib.mbt").write_text("///|\npub fn ping() -> Int {\n  1\n}\n", encoding="utf-8", newline="\n")
            old_zip = tiny_repo / "_build" / "publish" / "BigSaltyMan-cuesmith-0.1.0.zip"
            old_zip.parent.mkdir(parents=True, exist_ok=True)
            old_zip.write_bytes(sentinel_bytes)

            r_ok = audit_mooncakes_package(
                tiny_repo,
                version="0.1.0",
                skip_consumer_tests=True,
                allow_dirty=True,
            )
            if not old_zip.is_file() or old_zip.read_bytes() != sentinel_bytes:
                st1.fail("pre-existing _build/publish ZIP was modified or deleted during isolated moon package run")
            zip_path_str = str(r_ok.details.get("zip_path", ""))
            if not zip_path_str or r_ok.details.get("zip_bytes", 0) <= 0:
                st1.fail(f"isolated moon package did not produce a zip archive: {r_ok.errors}")
            if str((tiny_repo / "_build").resolve()) in zip_path_str:
                st1.fail(f"moon package zip leaked into repo _build/: {zip_path_str}")
            if r_ok.details.get("package_source") != "working_tree_dirty_preview":
                st1.fail(f"expected working_tree_dirty_preview source, got {r_ok.details!r}")

        # 1c: Strict mode (`allow_dirty=False`) packages from `git archive HEAD`,
        # isolating uncommitted edits and untracked files from the Mooncakes ZIP.
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_pkg_head_") as tmp:
            git_repo = Path(tmp)
            run_cmd(["git", "init", "-q"], cwd=git_repo)
            run_cmd(["git", "config", "core.autocrlf", "false"], cwd=git_repo)
            run_cmd(["git", "config", "user.name", "CueSmith Test"], cwd=git_repo)
            run_cmd(["git", "config", "user.email", "test@example.invalid"], cwd=git_repo)
            (git_repo / "moon.mod").write_text(
                f'name = "{EXPECTED_MODULE_NAME}"\n'
                'version = "0.1.0"\n'
                f'license = "{EXPECTED_LICENSE}"\n',
                encoding="utf-8",
                newline="\n",
            )
            (git_repo / "moon.pkg").write_text("", encoding="utf-8", newline="\n")
            committed_lib_bytes = b"///|\npub fn ping() -> Int {\n  1\n}\n"
            (git_repo / "lib.mbt").write_bytes(committed_lib_bytes)
            run_cmd(["git", "add", "moon.mod", "moon.pkg", "lib.mbt"], cwd=git_repo)
            commit_p = run_cmd(["git", "commit", "-q", "-m", "init"], cwd=git_repo)
            if commit_p.returncode != 0:
                st1.fail(f"git commit failed in self-test 1c: {commit_p.stderr}")
            else:
                # Break working tree & plant an untracked file; strict HEAD packaging must ignore both!
                (git_repo / "lib.mbt").write_text("SYNTAX ERROR {{{{", encoding="utf-8")
                (git_repo / "uncommitted_leak.mbt").write_text(
                    "///|\npub fn leaked() -> Int { 99 }\n",
                    encoding="utf-8",
                )
                captured_zip_evidence: dict[str, Any] = {}
                real_audit_zip = audit_mooncakes_zip

                def _capturing_audit_zip(zip_path: Path, **kwargs: Any) -> list[str]:
                    captured_zip_evidence["listed_files"] = list(kwargs.get("listed_files") or [])
                    with zipfile.ZipFile(zip_path, "r") as zf_cap:
                        captured_zip_evidence["zip_names"] = sorted(zf_cap.namelist())
                        if "lib.mbt" in zf_cap.namelist():
                            captured_zip_evidence["lib_bytes"] = zf_cap.read("lib.mbt")
                    return real_audit_zip(zip_path, **kwargs)

                with unittest.mock.patch(
                    f"{__name__}.audit_mooncakes_zip", side_effect=_capturing_audit_zip
                ):
                    r_head = audit_mooncakes_package(
                        git_repo,
                        version="0.1.0",
                        skip_consumer_tests=True,
                        allow_dirty=False,
                    )
                if r_head.details.get("package_source") != "git_archive_head":
                    st1.fail(f"expected package_source='git_archive_head', got {r_head.details!r}")
                if r_head.details.get("zip_bytes", 0) <= 0:
                    st1.fail(f"strict git archive HEAD packaging failed to produce zip: {r_head.errors}")
                zip_names = captured_zip_evidence.get("zip_names", [])
                pkg_listed = captured_zip_evidence.get("listed_files", [])
                if captured_zip_evidence.get("lib_bytes") != committed_lib_bytes:
                    st1.fail(
                        f"packaged lib.mbt bytes did not match committed HEAD bytes: "
                        f"got {captured_zip_evidence.get('lib_bytes')!r}"
                    )
                if "uncommitted_leak.mbt" in zip_names:
                    st1.fail(f"untracked file leaked into HEAD ZIP members: {zip_names!r}")
                if "uncommitted_leak.mbt" in pkg_listed:
                    st1.fail(f"untracked file leaked into HEAD moon package --list: {pkg_listed!r}")
                if any("moon package" in e for e in r_head.errors):
                    st1.fail(f"broken working-tree edit affected strict HEAD moon package: {r_head.errors}")
    except Exception as exc:
        st1.fail(f"unexpected exception: {exc}")
    cases.append(st1)

    # Self-test 2: TAR symlink LICENSE and hardlink entries fail Audit 1 (not accepted as delivered)
    st2 = AuditSectionResult(name="self_test_2_tar_symlink_and_hardlink_rejected")
    try:
        entries_sym: list[tuple[str, bytes | None, int, str]] = []
        for req in REQUIRED_GIT_ARCHIVE_FILES:
            if req == "LICENSE":
                entries_sym.append(("LICENSE", None, tarfile.SYMTYPE, "/etc/passwd"))
            else:
                entries_sym.append((req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, ""))
        tar_sym = _build_synthetic_tar(entries_sym)
        res_sym = AuditSectionResult(name="tar_sym")
        extracted_sym = audit_git_archive_tar(tar_sym, res_sym)
        if res_sym.passed:
            st2.fail("TAR with symlink LICENSE unexpectedly passed Audit 1")
        if "LICENSE" in extracted_sym:
            st2.fail("symlink LICENSE was incorrectly counted as a regular delivered file")
        if not any("symlink" in e and "LICENSE" in e for e in res_sym.errors):
            st2.fail(f"missing explicit symlink error for LICENSE: {res_sym.errors}")
        if not any("missing required deliverable" in e and "LICENSE" in e for e in res_sym.errors):
            st2.fail(f"symlink LICENSE was accepted as delivered instead of missing: {res_sym.errors}")

        entries_lnk: list[tuple[str, bytes | None, int, str]] = [
            (req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, "")
            for req in REQUIRED_GIT_ARCHIVE_FILES
        ]
        entries_lnk.append(("docs/hardlinked.md", None, tarfile.LNKTYPE, "README.md"))
        tar_lnk = _build_synthetic_tar(entries_lnk)
        res_lnk = AuditSectionResult(name="tar_lnk")
        audit_git_archive_tar(tar_lnk, res_lnk)
        if res_lnk.passed:
            st2.fail("TAR with hardlink unexpectedly passed Audit 1")
        if not any("hardlink" in e and "docs/hardlinked.md" in e for e in res_lnk.errors):
            st2.fail(f"missing explicit hardlink error for docs/hardlinked.md: {res_lnk.errors}")
    except Exception as exc:
        st2.fail(f"unexpected exception: {exc}")
    cases.append(st2)

    # Self-test 3: ZIP symlink entry rejected in Audit 2 and safe_extract_zip
    st3 = AuditSectionResult(name="self_test_3_zip_symlink_rejected")
    try:
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_zip_") as tmp:
            bad_zip = Path(tmp) / "symlink_pkg.zip"
            with zipfile.ZipFile(bad_zip, "w") as zf:
                for req in REQUIRED_PKG_FILES:
                    zi = zipfile.ZipInfo(req)
                    if req == "LICENSE":
                        zi.external_attr = (stat.S_IFLNK | 0o777) << 16
                        zf.writestr(zi, "/etc/passwd")
                    else:
                        zi.external_attr = (stat.S_IFREG | 0o644) << 16
                        zf.writestr(zi, _synthetic_legal_file_bytes(req))
            res_zip = AuditSectionResult(name="zip_sym")
            entries = audit_mooncakes_zip(bad_zip, listed_files=None, res=res_zip)
            if res_zip.passed:
                st3.fail("ZIP with symlink LICENSE unexpectedly passed Audit 2")
            if "LICENSE" in entries:
                st3.fail("ZIP symlink LICENSE was counted as a regular file")
            if not any("symlink" in e and "LICENSE" in e for e in res_zip.errors):
                st3.fail(f"missing explicit ZIP symlink error for LICENSE: {res_zip.errors}")
            if not any("required file missing" in e and "LICENSE" in e for e in res_zip.errors):
                st3.fail(f"ZIP symlink LICENSE was accepted as required deliverable: {res_zip.errors}")

            raised = False
            try:
                safe_extract_zip(bad_zip, Path(tmp) / "out")
            except ValueError:
                raised = True
            if not raised:
                st3.fail("safe_extract_zip failed to raise ValueError on symlink entry")
    except Exception as exc:
        st3.fail(f"unexpected exception: {exc}")
    cases.append(st3)

    # Self-test 4: Reference-style relative link fails Audit 3; valid absolute ref links pass
    st4 = AuditSectionResult(name="self_test_4_reference_style_markdown_links")
    try:
        valid_readme = (
            "[CUE][cue] and [CLI][]\n\n"
            "```md\n[ignored][r]\n\n[r]: docs/ignored.md\n```\n\n"
            "Inline code `[code][c]` should be ignored.\n\n"
            "[cue]: <https://cuelang.org/> \"CUE\"\n"
            "[CLI]: https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md\n"
            + _synthetic_readme_legal_footer()
        )
        bad_rel_readme = "See [guide][g]\n\n[g]: docs/guide.md\n"
        bad_collapsed_readme = "See [guide][]\n\n[guide]: docs/guide.md\n"
        bad_missing_repo_readme = (
            "See [missing][m]\n\n"
            "[m]: https://github.com/BigSaltyMan/cuesmith/blob/master/docs/no_such_file.md\n"
        )

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_md_rel_") as tmp:
            _create_minimal_audit3_repo(Path(tmp), bad_rel_readme, valid_readme)
            res_rel, _ = audit_metadata_and_links(Path(tmp))
            if res_rel.passed:
                st4.fail("reference-style relative link `[guide][g]\\n\\n[g]: docs/guide.md` unexpectedly passed Audit 3")
            if not any("docs/guide.md" in e and "non-absolute" in e for e in res_rel.errors):
                st4.fail(f"missing non-absolute error for docs/guide.md: {res_rel.errors}")

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_md_col_") as tmp:
            _create_minimal_audit3_repo(Path(tmp), valid_readme, bad_collapsed_readme)
            res_col, _ = audit_metadata_and_links(Path(tmp))
            if res_col.passed:
                st4.fail("collapsed reference-style relative link `[guide][]` unexpectedly passed Audit 3")

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_md_miss_") as tmp:
            _create_minimal_audit3_repo(Path(tmp), bad_missing_repo_readme, valid_readme)
            res_miss, _ = audit_metadata_and_links(Path(tmp))
            if res_miss.passed:
                st4.fail("reference-style link to missing repo file unexpectedly passed Audit 3")
            if not any("missing repo file" in e for e in res_miss.errors):
                st4.fail(f"missing repo-file error for reference link: {res_miss.errors}")

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_md_ok_") as tmp:
            _create_minimal_audit3_repo(Path(tmp), valid_readme, valid_readme)
            res_valid, _ = audit_metadata_and_links(Path(tmp))
            if not res_valid.passed:
                st4.fail(f"valid reference-style absolute links failed Audit 3: {res_valid.errors}")
    except Exception as exc:
        st4.fail(f"unexpected exception: {exc}")
    cases.append(st4)

    # Self-test 5: NUL-delimited Git path parser handles non-ASCII `说明.cue` cleanly
    st5 = AuditSectionResult(name="self_test_5_nul_delimited_non_ascii_git_paths")
    try:
        non_ascii_name = "说明.cue"
        raw_ls = b"README.md\x00docs/" + non_ascii_name.encode("utf-8") + b"\x00" + non_ascii_name.encode("utf-8") + b"\x00"
        parsed_ls = parse_git_nul_paths(raw_ls)
        expected_ls = ["README.md", f"docs/{non_ascii_name}", non_ascii_name]
        if parsed_ls != expected_ls:
            st5.fail(f"parse_git_nul_paths mismatch: got {parsed_ls!r}, expected {expected_ls!r}")

        raw_status = (
            b"?? " + non_ascii_name.encode("utf-8") + b"\x00"
            + b"R  new/" + non_ascii_name.encode("utf-8") + b"\x00"
            + b"old/" + non_ascii_name.encode("utf-8") + b"\x00"
        )
        parsed_status = parse_git_status_porcelain_z(raw_status)
        expected_status = [
            f"?? {non_ascii_name}",
            f"R  old/{non_ascii_name} -> new/{non_ascii_name}",
        ]
        if parsed_status != expected_status:
            st5.fail(
                f"parse_git_status_porcelain_z mismatch: got {parsed_status!r}, expected {expected_status!r}"
            )

        # Real git round-trip with core.quotepath=true to prove zero octal escaping.
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_git_utf8_") as tmp:
            git_repo = Path(tmp)
            init_p = run_cmd(["git", "init", "-q"], cwd=git_repo)
            if init_p.returncode != 0:
                st5.fail(f"git init failed: {init_p.stderr}")
            else:
                (git_repo / non_ascii_name).write_text("a: 1\n", encoding="utf-8")
                ls_p = run_cmd(
                    ["git", "-c", "core.quotepath=true", "ls-files", "--others", "--exclude-standard", "-z"],
                    cwd=git_repo,
                    binary=True,
                )
                status_p = run_cmd(
                    ["git", "-c", "core.quotepath=true", "status", "--porcelain", "-z"],
                    cwd=git_repo,
                    binary=True,
                )
                got_ls = parse_git_nul_paths(ls_p.stdout)
                got_st = parse_git_status_porcelain_z(status_p.stdout)
                if got_ls != [non_ascii_name]:
                    st5.fail(f"real git ls-files -z failed for {non_ascii_name!r}: got {got_ls!r}")
                if got_st != [f"?? {non_ascii_name}"]:
                    st5.fail(f"real git status --porcelain -z failed for {non_ascii_name!r}: got {got_st!r}")
    except Exception as exc:
        st5.fail(f"unexpected exception: {exc}")
    cases.append(st5)

    # Self-test 6: TAR & ZIP backslash paths, traversal/drive prefixes, and duplicate/case collisions rejected
    st6 = AuditSectionResult(name="self_test_6_tar_and_zip_backslash_and_collision_rejected")
    try:
        base_tar_entries: list[tuple[str, bytes | None, int, str]] = [
            (req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, "")
            for req in REQUIRED_GIT_ARCHIVE_FILES
        ]

        # 6a: TAR with BOTH docs/guide.md and docs\guide.md plus duplicate entry -> Audit 1 REJECTS it
        tar_bs_dup = _build_synthetic_tar(
            base_tar_entries
            + [
                ("docs/guide.md", b"v1\n", tarfile.REGTYPE, ""),
                ("docs\\guide.md", b"v2\n", tarfile.REGTYPE, ""),
                ("docs/guide.md", b"v3\n", tarfile.REGTYPE, ""),
            ]
        )
        res_tar_bs = AuditSectionResult(name="tar_bs_dup")
        audit_git_archive_tar(tar_bs_dup, res_tar_bs)
        if res_tar_bs.passed:
            st6.fail("TAR with docs/guide.md, docs\\guide.md, and duplicate unexpectedly passed Audit 1")
        if not any("backslash" in e and "docs\\\\guide.md" in e for e in res_tar_bs.errors):
            st6.fail(f"missing literal backslash error for docs\\guide.md: {res_tar_bs.errors}")
        if not any("duplicate/colliding" in e and "docs/guide.md" in e for e in res_tar_bs.errors):
            st6.fail(f"missing duplicate entry error for docs/guide.md: {res_tar_bs.errors}")

        # 6b: TAR with normalized duplicate (./docs/guide.md vs docs/guide.md) and case-folded collision
        tar_coll = _build_synthetic_tar(
            base_tar_entries
            + [
                ("docs/guide.md", b"v1\n", tarfile.REGTYPE, ""),
                ("./docs/guide.md", b"v2\n", tarfile.REGTYPE, ""),
                ("docs/Guide.md", b"v3\n", tarfile.REGTYPE, ""),
            ]
        )
        res_tar_coll = AuditSectionResult(name="tar_coll")
        audit_git_archive_tar(tar_coll, res_tar_coll)
        if res_tar_coll.passed:
            st6.fail("TAR with normalized/case-folded collisions unexpectedly passed Audit 1")
        if not any("./docs/guide.md" in e and "docs/guide.md" in e for e in res_tar_coll.errors):
            st6.fail(f"missing normalized duplicate collision error: {res_tar_coll.errors}")
        if not any("case-insensitive" in e and "docs/Guide.md" in e for e in res_tar_coll.errors):
            st6.fail(f"missing case-insensitive collision error: {res_tar_coll.errors}")

        # 6c: TAR with leading /, drive prefix, .. traversal, and NUL check
        tar_unsafe = _build_synthetic_tar(
            base_tar_entries
            + [
                ("/abs/path.md", b"x\n", tarfile.REGTYPE, ""),
                ("C:/evil.md", b"x\n", tarfile.REGTYPE, ""),
                ("docs/../escape.md", b"x\n", tarfile.REGTYPE, ""),
            ]
        )
        res_tar_unsafe = AuditSectionResult(name="tar_unsafe")
        audit_git_archive_tar(tar_unsafe, res_tar_unsafe)
        if res_tar_unsafe.passed:
            st6.fail("TAR with unsafe paths unexpectedly passed Audit 1")
        if not any("leading '/'" in e for e in res_tar_unsafe.errors):
            st6.fail(f"missing leading '/' rejection: {res_tar_unsafe.errors}")
        if not any("drive prefix" in e for e in res_tar_unsafe.errors):
            st6.fail(f"missing drive prefix rejection: {res_tar_unsafe.errors}")
        if not any("'..'" in e for e in res_tar_unsafe.errors):
            st6.fail(f"missing '..' traversal rejection: {res_tar_unsafe.errors}")
        nul_rel, nul_err = validate_archive_entry_path("docs/bad\x00.md", is_dir=False)
        if nul_rel is not None or nul_err is None or "NUL" not in nul_err:
            st6.fail(f"NUL byte path was not rejected: rel={nul_rel!r}, err={nul_err!r}")

        # 6d: ZIP with backslash, duplicate, and case-folded collision rejected in Audit 2 & safe_extract_zip
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_zip_coll_") as tmp:
            bad_zip = Path(tmp) / "colliding_pkg.zip"
            with warnings.catch_warnings():
                warnings.simplefilter("ignore", UserWarning)
                with zipfile.ZipFile(bad_zip, "w") as zf:
                    for req in REQUIRED_PKG_FILES:
                        zi = zipfile.ZipInfo(req)
                        zi.external_attr = (stat.S_IFREG | 0o644) << 16
                        zf.writestr(zi, _synthetic_legal_file_bytes(req))
                    for extra_name in (
                        "extra/a.mbt",
                        "extra\\a.mbt",
                        "extra/a.mbt",
                        "extra/A.mbt",
                        "C:/drive.mbt",
                    ):
                        # Assign raw filename after ZipInfo() so Windows os.sep normalization
                        # does not rewrite literal backslashes before writing the ZIP header.
                        zi = zipfile.ZipInfo()
                        zi.filename = extra_name
                        zi.external_attr = (stat.S_IFREG | 0o644) << 16
                        zf.writestr(zi, "// test\n")
            res_zip = AuditSectionResult(name="zip_coll")
            audit_mooncakes_zip(bad_zip, listed_files=None, res=res_zip)
            if res_zip.passed:
                st6.fail("ZIP with backslash/duplicate/case collision unexpectedly passed Audit 2")
            if not any("backslash" in e and "extra\\\\a.mbt" in e for e in res_zip.errors):
                st6.fail(f"missing ZIP backslash error: {res_zip.errors}")
            if not any("duplicate/colliding" in e and "extra/a.mbt" in e for e in res_zip.errors):
                st6.fail(f"missing ZIP duplicate error: {res_zip.errors}")
            if not any("case-insensitive" in e and "extra/A.mbt" in e for e in res_zip.errors):
                st6.fail(f"missing ZIP case-collision error: {res_zip.errors}")
            if not any("drive prefix" in e and "C:/drive.mbt" in e for e in res_zip.errors):
                st6.fail(f"missing ZIP drive-prefix error: {res_zip.errors}")
            raised = False
            try:
                safe_extract_zip(bad_zip, Path(tmp) / "out")
            except ValueError:
                raised = True
            if not raised:
                st6.fail("safe_extract_zip failed to raise ValueError on unsafe/colliding ZIP")
    except Exception as exc:
        st6.fail(f"unexpected exception: {exc}")
    cases.append(st6)

    # Self-test 7: Non-UTF-8 raw Git path bytes round-trip without U+FFFD corruption and JSON-serialize safely
    st7 = AuditSectionResult(name="self_test_7_non_utf8_git_paths_os_fsdecode")
    try:
        raw_bad = b"bad_\xff.cue\x00"
        parsed_bad = parse_git_nul_paths(raw_bad)
        if len(parsed_bad) != 1:
            st7.fail(f"expected 1 parsed path, got {parsed_bad!r}")
        else:
            p = parsed_bad[0]
            if "\ufffd" in p:
                st7.fail(f"non-UTF-8 path was silently corrupted with U+FFFD: {p!r}")
            if p.encode("utf-8", errors="surrogateescape") != b"bad_\xff.cue":
                st7.fail(f"non-UTF-8 path did not round-trip back to original bytes: {p!r}")
            if os.name == "posix" and os.fsencode(p) != b"bad_\xff.cue":
                st7.fail(f"POSIX os.fsencode round-trip failed: {p!r}")

        raw_status_bad = b"?? bad_\xff.cue\x00R  new_\xfe.cue\x00old_\xff.cue\x00"
        parsed_st_bad = parse_git_status_porcelain_z(raw_status_bad)
        if len(parsed_st_bad) != 2 or any("\ufffd" in item for item in parsed_st_bad):
            st7.fail(f"porcelain status parser corrupted non-UTF-8 bytes: {parsed_st_bad!r}")
        elif parsed_st_bad[0].encode("utf-8", errors="surrogateescape") != b"?? bad_\xff.cue":
            st7.fail(f"porcelain status entry did not preserve raw bytes: {parsed_st_bad[0]!r}")

        diag = AuditSectionResult(name="surrogate_diag")
        diag.fail(f"dirty path: {parsed_bad[0]}")
        diag.details["raw_path"] = parsed_bad[0]
        encoded_json = json.dumps(sanitize_for_json(diag.to_dict()), ensure_ascii=False).encode(
            "utf-8"
        )
        decoded_json = encoded_json.decode("utf-8")
        if "\\xff" not in decoded_json or "\ufffd" in decoded_json:
            st7.fail(f"unexpected sanitized JSON diagnostic output: {decoded_json!r}")
    except Exception as exc:
        st7.fail(f"unexpected exception: {exc}")
    cases.append(st7)

    # Self-test 8: Blockquote-prefixed Markdown reference link definitions caught,
    # while 4-space / tab indented code blocks are NOT falsely flagged
    st8 = AuditSectionResult(name="self_test_8_blockquote_markdown_ref_links")
    try:
        valid_bq_readme = (
            "[CLI][cli]\n\n"
            "> ```md\n"
            "> [ignored][r]\n"
            ">\n"
            "> [r]: docs/ignored.md\n"
            "> ```\n\n"
            "Indented code example (4 spaces and tab before `>`):\n\n"
            "    > [g]: docs/guide.md\n"
            "    > [inline](docs/inline.md)\n"
            "\t> [t]: docs/tab_guide.md\n\n"
            "> Indented code inside blockquote:\n"
            ">\n"
            ">     > [bqcode]: docs/bq_code.md\n\n"
            "10. Indented code inside ordered list item (8 spaces = 4 list + 4 code):\n\n"
            "        [listcode](docs/list_code.md)\n\n"
            "10. Blockquoted fence inside ordered list continuation:\n\n"
            "    > ```md\n"
            "    > [ignored_nested](docs/ignored_nested.md)\n"
            "    >\n"
            "    > [ign_ref]: docs/ignored_nested_ref.md\n"
            "    > ```\n\n"
            "- 外层\n"
            "  -\t> ```md\n"
            "    > [指南](docs/guide.md)\n"
            "    > ```\n\n"
            ">     [ign_bq_sp](docs/ign.md)\n\n"
            ">\t\t[ign_bq_tab](docs/ign.md)\n\n"
            "-     [ign_li_sp](docs/ign.md)\n\n"
            "-\t\t[ign_li_tab](docs/ign.md)\n\n"
            "- outer\n"
            "  \t>\t\t[ign_nested_tab](docs/ign.md)\n\n"
            "Paragraph without blank line:\n"
            "    > [para_code]: docs/para_code.md\n\n"
            "> [cli]: https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md\n"
            + _synthetic_readme_legal_footer()
        )
        bad_bq_single = "See [guide][g]\n\n> [g]: docs/guide.md\n"
        bad_bq_indented_3 = "See [guide][g]\n\n   > [g]: docs/guide.md\n"
        bad_bq_nested = "See [guide][g]\n\n> > [g]: docs/guide.md\n"
        bad_bq_multiline = "See [guide][g]\n\n> [g]:\n> docs/guide.md\n"
        bad_bq_unclosed_fence = "> ```md\n> code\n\n[g]: docs/guide.md\n"
        bad_list_cont_inline = "10. 说明\n\n    [指南](docs/guide.md)\n"
        bad_list_cont_ref = "10. 说明\n\n    [g]: docs/guide.md\n\nSee [g]\n"
        bad_list_cont_bq = "> 10. 说明\n>\n>     [指南](docs/guide.md)\n"
        bad_list_nested_cont = "- outer\n  - inner\n\n    [指南](docs/guide.md)\n"
        bad_list_bq_unclosed_fence = (
            "10. 说明\n\n    > ```md\n    > [code](docs/code.md)\n\n    [指南](docs/guide.md)\n"
        )
        bad_nested_tab_list_bq_unclosed_fence = (
            "- 外层\n  -\t> ```md\n    > [code](docs/code.md)\n\n    [指南](docs/guide.md)\n"
        )
        bad_list_open_indented_then_para = (
            "-     [ign](docs/ign.md)\n  [指南](docs/guide.md)\n"
        )
        bad_para_cont = "para\n    [指南](docs/guide.md)\n"
        bad_bq_para_cont = "> para\n>     [指南](docs/guide.md)\n"
        bad_list_para_cont = "- para\n      [指南](docs/guide.md)\n"

        for label, bad_md in (
            ("single blockquote", bad_bq_single),
            ("3-space indented blockquote", bad_bq_indented_3),
            ("nested blockquote", bad_bq_nested),
            ("multiline blockquote", bad_bq_multiline),
            ("unclosed blockquote fence", bad_bq_unclosed_fence),
            ("ordered list continuation inline link", bad_list_cont_inline),
            ("ordered list continuation ref link", bad_list_cont_ref),
            ("blockquoted ordered list continuation", bad_list_cont_bq),
            ("nested bullet list continuation", bad_list_nested_cont),
            ("unclosed list-nested blockquote fence", bad_list_bq_unclosed_fence),
            ("unclosed nested tab-list blockquote fence", bad_nested_tab_list_bq_unclosed_fence),
            ("indented code on list opening followed by para", bad_list_open_indented_then_para),
            ("paragraph 4-space continuation", bad_para_cont),
            ("blockquote paragraph 4-space continuation", bad_bq_para_cont),
            ("list paragraph 4-space continuation", bad_list_para_cont),
        ):
            with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_bq_") as tmp:
                _create_minimal_audit3_repo(Path(tmp), bad_md, valid_bq_readme)
                res_bq, _ = audit_metadata_and_links(Path(tmp))
                if res_bq.passed:
                    st8.fail(f"{label} relative ref link unexpectedly passed Audit 3")
                if not any("docs/guide.md" in e and "non-absolute" in e for e in res_bq.errors):
                    st8.fail(
                        f"{label} missing non-absolute error for docs/guide.md: {res_bq.errors}"
                    )

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_bq_ok_") as tmp:
            _create_minimal_audit3_repo(Path(tmp), valid_bq_readme, valid_bq_readme)
            res_bq_ok, _ = audit_metadata_and_links(Path(tmp))
            if not res_bq_ok.passed:
                st8.fail(
                    f"valid blockquoted absolute ref link / indented code failed Audit 3: {res_bq_ok.errors}"
                )
    except Exception as exc:
        st8.fail(f"unexpected exception: {exc}")
    cases.append(st8)

    # Self-test 9: TAR & ZIP path segments ending with trailing '.' or ' ' rejected
    st9 = AuditSectionResult(name="self_test_9_trailing_dot_and_space_archive_segments_rejected")
    try:
        base_tar_entries = [
            (req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, "")
            for req in REQUIRED_GIT_ARCHIVE_FILES
        ]
        tar_trailing = _build_synthetic_tar(
            base_tar_entries
            + [
                ("docs/a.cue", b"a: 1\n", tarfile.REGTYPE, ""),
                ("docs/a.cue.", b"a: 2\n", tarfile.REGTYPE, ""),
                ("docs/a.cue ", b"a: 3\n", tarfile.REGTYPE, ""),
                ("docs/sub./b.cue", b"b: 1\n", tarfile.REGTYPE, ""),
            ]
        )
        res_tar_tr = AuditSectionResult(name="tar_trailing")
        audit_git_archive_tar(tar_trailing, res_tar_tr)
        if res_tar_tr.passed:
            st9.fail("TAR with trailing '.' and space segments unexpectedly passed Audit 1")
        for expected_seg in ("docs/a.cue.", "docs/a.cue ", "docs/sub./b.cue"):
            if not any(expected_seg in e and "trailing" in e for e in res_tar_tr.errors):
                st9.fail(f"missing TAR trailing-char error for {expected_seg!r}: {res_tar_tr.errors}")

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_zip_trail_") as tmp:
            trail_zip = Path(tmp) / "trailing_pkg.zip"
            with zipfile.ZipFile(trail_zip, "w") as zf:
                for req in REQUIRED_PKG_FILES:
                    zi = zipfile.ZipInfo(req)
                    zi.external_attr = (stat.S_IFREG | 0o644) << 16
                    zf.writestr(zi, _synthetic_legal_file_bytes(req))
                for extra_name in ("docs/a.cue", "docs/a.cue.", "docs/a.cue "):
                    zi = zipfile.ZipInfo()
                    zi.filename = extra_name
                    zi.external_attr = (stat.S_IFREG | 0o644) << 16
                    zf.writestr(zi, "a: 1\n")

            res_zip_tr = AuditSectionResult(name="zip_trailing")
            audit_mooncakes_zip(trail_zip, listed_files=None, res=res_zip_tr)
            if res_zip_tr.passed:
                st9.fail("ZIP with trailing '.' and space segments unexpectedly passed Audit 2")
            for expected_seg in ("docs/a.cue.", "docs/a.cue "):
                if not any(expected_seg in e and "trailing" in e for e in res_zip_tr.errors):
                    st9.fail(
                        f"missing ZIP trailing-char error for {expected_seg!r}: {res_zip_tr.errors}"
                    )
            raised = False
            try:
                safe_extract_zip(trail_zip, Path(tmp) / "out")
            except ValueError:
                raised = True
            if not raised:
                st9.fail("safe_extract_zip failed to raise ValueError on trailing '.' / space entry")
    except Exception as exc:
        st9.fail(f"unexpected exception: {exc}")
    cases.append(st9)

    # Self-test 10: Corrupted or truncated ZIP Local File Header hard-fails Audit 2
    st10 = AuditSectionResult(name="self_test_10_corrupt_zip_lfh_hard_failure")
    try:
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_zip_lfh_") as tmp:
            good_zip = Path(tmp) / "base.zip"
            with zipfile.ZipFile(good_zip, "w") as zf:
                for req in REQUIRED_PKG_FILES:
                    zi = zipfile.ZipInfo(req)
                    zi.external_attr = (stat.S_IFREG | 0o644) << 16
                    zf.writestr(zi, _synthetic_legal_file_bytes(req))

            # 10a: Invalid LFH signature (!= b"PK\x03\x04")
            raw_sig = bytearray(good_zip.read_bytes())
            if raw_sig[:4] != b"PK\x03\x04":
                st10.fail("expected base zip to start with LFH signature PK\\x03\\x04")
            raw_sig[:4] = b"XXXX"
            bad_sig_zip = Path(tmp) / "corrupt_lfh_sig.zip"
            bad_sig_zip.write_bytes(bytes(raw_sig))

            raised_read = False
            with zipfile.ZipFile(bad_sig_zip, "r") as zf:
                try:
                    _read_zip_raw_entry_names(bad_sig_zip, zf, zf.infolist())
                except ValueError as exc:
                    raised_read = "local file header" in str(exc).lower()
            if not raised_read:
                st10.fail("_read_zip_raw_entry_names failed to raise ValueError on corrupt LFH signature")

            res_sig = AuditSectionResult(name="zip_corrupt_lfh_sig")
            audit_mooncakes_zip(bad_sig_zip, listed_files=None, res=res_sig)
            if res_sig.passed:
                st10.fail("corrupt LFH signature unexpectedly passed Audit 2")
            if not any("local file header" in e.lower() for e in res_sig.errors):
                st10.fail(f"missing LFH error on corrupt signature: {res_sig.errors}")

            raised_extract = False
            try:
                safe_extract_zip(bad_sig_zip, Path(tmp) / "out_sig")
            except ValueError:
                raised_extract = True
            if not raised_extract:
                st10.fail("safe_extract_zip failed to raise ValueError on corrupt LFH signature")

            # 10b: Truncated LFH filename (LFH name_len larger than file size)
            raw_trunc = bytearray(good_zip.read_bytes())
            # Bytes 26..28 in the first LFH hold filename length (uint16 little-endian).
            raw_trunc[26:28] = (65535).to_bytes(2, "little")
            bad_trunc_zip = Path(tmp) / "corrupt_lfh_trunc.zip"
            bad_trunc_zip.write_bytes(bytes(raw_trunc))

            res_trunc = AuditSectionResult(name="zip_corrupt_lfh_trunc")
            audit_mooncakes_zip(bad_trunc_zip, listed_files=None, res=res_trunc)
            if res_trunc.passed:
                st10.fail("truncated LFH filename unexpectedly passed Audit 2")
            if not any("local file header" in e.lower() for e in res_trunc.errors):
                st10.fail(f"missing LFH error on truncated filename: {res_trunc.errors}")

            # 10c: Truncated LFH extra field (LFH extra_len larger than file size)
            raw_extra = bytearray(good_zip.read_bytes())
            # Bytes 28..30 in the first LFH hold extra field length (uint16 little-endian).
            raw_extra[28:30] = (65535).to_bytes(2, "little")
            bad_extra_zip = Path(tmp) / "corrupt_lfh_extra.zip"
            bad_extra_zip.write_bytes(bytes(raw_extra))

            res_extra = AuditSectionResult(name="zip_corrupt_lfh_extra")
            audit_mooncakes_zip(bad_extra_zip, listed_files=None, res=res_extra)
            if res_extra.passed:
                st10.fail("truncated LFH extra_len unexpectedly passed Audit 2")
            if not any("extra field" in e.lower() for e in res_extra.errors):
                st10.fail(f"missing LFH extra_len error: {res_extra.errors}")
            raised_extra = False
            try:
                safe_extract_zip(bad_extra_zip, Path(tmp) / "out_extra")
            except ValueError as exc:
                raised_extra = "extra field" in str(exc).lower()
            if not raised_extra:
                st10.fail("safe_extract_zip failed to raise ValueError on truncated LFH extra_len")

            # 10d: LFH extra_len small enough to stay before EOF, but overflowing into the next entry
            raw_overflow = bytearray(good_zip.read_bytes())
            # Inflate first entry's LFH extra_len by 64 bytes so it spills into entry 2 while < file size.
            raw_overflow[28:30] = (64).to_bytes(2, "little")
            bad_overflow_zip = Path(tmp) / "corrupt_lfh_extra_overflow.zip"
            bad_overflow_zip.write_bytes(bytes(raw_overflow))

            res_overflow = AuditSectionResult(name="zip_corrupt_lfh_extra_overflow")
            audit_mooncakes_zip(bad_overflow_zip, listed_files=None, res=res_overflow)
            if res_overflow.passed:
                st10.fail("overflowing LFH extra_len into next entry unexpectedly passed Audit 2")
            if not any("overflows entry boundary" in e.lower() for e in res_overflow.errors):
                st10.fail(f"missing LFH boundary overflow error: {res_overflow.errors}")
            raised_overflow = False
            try:
                safe_extract_zip(bad_overflow_zip, Path(tmp) / "out_overflow")
            except ValueError as exc:
                raised_overflow = "overflows entry boundary" in str(exc).lower()
            if not raised_overflow:
                st10.fail(
                    "safe_extract_zip failed to raise ValueError on LFH extra_len overflowing next entry"
                )
    except Exception as exc:
        st10.fail(f"unexpected exception: {exc}")
    cases.append(st10)

    # Self-test 11: --allow-dirty preserves literal '\\' from Git paths and fails closed
    st11 = AuditSectionResult(name="self_test_11_allow_dirty_literal_backslash_rejected")
    try:
        raw_bs_ls = b"docs\\guide.md\x00docs/guide.md\x00"
        parsed_bs_ls = parse_git_nul_paths(raw_bs_ls)
        if parsed_bs_ls != ["docs\\guide.md", "docs/guide.md"]:
            st11.fail(
                f"parse_git_nul_paths rewrote literal backslash: got {parsed_bs_ls!r}"
            )

        raw_bs_status = b"?? docs\\guide.md\x00"
        parsed_bs_status = parse_git_status_porcelain_z(raw_bs_status)
        if parsed_bs_status != ["?? docs\\guide.md"]:
            st11.fail(
                f"parse_git_status_porcelain_z rewrote literal backslash: got {parsed_bs_status!r}"
            )

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_wt_bs_") as tmp:
            wt_root = Path(tmp)
            (wt_root / "docs").mkdir(parents=True, exist_ok=True)
            (wt_root / "docs" / "guide.md").write_text("# benign\n", encoding="utf-8")
            res_wt = AuditSectionResult(name="wt_bs")
            kept = audit_worktree_paths(wt_root, ["docs\\guide.md", "docs/guide.md"], res_wt)
            if res_wt.passed:
                st11.fail("audit_worktree_paths failed to reject literal backslash path docs\\guide.md")
            if not any("backslash" in e and "docs\\\\guide.md" in e for e in res_wt.errors):
                st11.fail(f"missing literal backslash error in worktree audit: {res_wt.errors}")
            if kept != ["docs/guide.md"]:
                st11.fail(f"unexpected kept worktree files: {kept!r}")
    except Exception as exc:
        st11.fail(f"unexpected exception: {exc}")
    cases.append(st11)

    # Self-test 12: NTFS ADS / colon segments (e.g. docs/a.cue::$DATA) rejected in TAR, ZIP, & worktree
    st12 = AuditSectionResult(name="self_test_12_ntfs_ads_colon_archive_segments_rejected")
    try:
        base_tar_entries = [
            (req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, "")
            for req in REQUIRED_GIT_ARCHIVE_FILES
        ]
        tar_ads = _build_synthetic_tar(
            base_tar_entries
            + [
                ("docs/a.cue", b"a: 1\n", tarfile.REGTYPE, ""),
                ("docs/a.cue::$DATA", b"a: 2\n", tarfile.REGTYPE, ""),
                ("docs/sub:stream/b.cue", b"b: 1\n", tarfile.REGTYPE, ""),
            ]
        )
        res_tar_ads = AuditSectionResult(name="tar_ads")
        audit_git_archive_tar(tar_ads, res_tar_ads)
        if res_tar_ads.passed:
            st12.fail("TAR with NTFS ADS ':' segments unexpectedly passed Audit 1")
        for expected_seg in ("docs/a.cue::$DATA", "docs/sub:stream/b.cue"):
            if not any(expected_seg in e and "forbidden ':'" in e for e in res_tar_ads.errors):
                st12.fail(f"missing TAR colon error for {expected_seg!r}: {res_tar_ads.errors}")

        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_zip_ads_") as tmp:
            ads_zip = Path(tmp) / "ads_pkg.zip"
            with zipfile.ZipFile(ads_zip, "w") as zf:
                for req in REQUIRED_PKG_FILES:
                    zi = zipfile.ZipInfo(req)
                    zi.external_attr = (stat.S_IFREG | 0o644) << 16
                    zf.writestr(zi, _synthetic_legal_file_bytes(req))
                for extra_name in ("docs/a.cue", "docs/a.cue::$DATA", "docs/sub:stream/b.cue"):
                    zi = zipfile.ZipInfo()
                    zi.filename = extra_name
                    zi.external_attr = (stat.S_IFREG | 0o644) << 16
                    zf.writestr(zi, "a: 1\n")

            res_zip_ads = AuditSectionResult(name="zip_ads")
            audit_mooncakes_zip(ads_zip, listed_files=None, res=res_zip_ads)
            if res_zip_ads.passed:
                st12.fail("ZIP with NTFS ADS ':' segments unexpectedly passed Audit 2")
            for expected_seg in ("docs/a.cue::$DATA", "docs/sub:stream/b.cue"):
                if not any(expected_seg in e and "forbidden ':'" in e for e in res_zip_ads.errors):
                    st12.fail(f"missing ZIP colon error for {expected_seg!r}: {res_zip_ads.errors}")
            raised_ads = False
            try:
                safe_extract_zip(ads_zip, Path(tmp) / "out")
            except ValueError as exc:
                raised_ads = "forbidden ':'" in str(exc)
            if not raised_ads:
                st12.fail("safe_extract_zip failed to raise ValueError on NTFS ADS ':' entry")

            wt_root = Path(tmp) / "wt"
            (wt_root / "docs").mkdir(parents=True, exist_ok=True)
            (wt_root / "docs" / "a.cue").write_text("a: 1\n", encoding="utf-8")
            res_wt_ads = AuditSectionResult(name="wt_ads")
            kept_ads = audit_worktree_paths(
                wt_root, ["docs/a.cue", "docs/a.cue::$DATA"], res_wt_ads
            )
            if res_wt_ads.passed:
                st12.fail("audit_worktree_paths failed to reject docs/a.cue::$DATA")
            if not any("forbidden ':'" in e for e in res_wt_ads.errors):
                st12.fail(f"missing worktree colon error: {res_wt_ads.errors}")
            if kept_ads != ["docs/a.cue"]:
                st12.fail(f"unexpected kept worktree files for ADS test: {kept_ads!r}")
    except Exception as exc:
        st12.fail(f"unexpected exception: {exc}")
    cases.append(st12)

    # Self-test 13: Single-fault truncated/missing Unicode-3.0 notice & missing README link rejections
    st13 = AuditSectionResult(name="self_test_13_unicode_3_0_verbatim_and_readme_links")
    try:
        truncated_lic = (
            "UNICODE LICENSE V3\n\nCOPYRIGHT AND PERMISSION NOTICE\n\n"
            "Except as contained in this notice, authorization of the copyright holder.\n"
        )
        truncated_notice = "CueSmith\n\n" + truncated_lic
        truncated_commented = "\n".join(
            f"// {line}" if line else "//"
            for line in truncated_lic.rstrip("\n").splitlines()
        )
        truncated_regex_ucd = (
            "// Unicode 16.0.0\n// SPDX-License-Identifier: Unicode-3.0\n//\n"
            + truncated_commented
            + "\n"
        )

        two_line_apache = b"Apache License\nVersion 2.0\n"
        unicode_only_notice = load_validated_license_bytes(
            "LICENSES/Unicode-3.0.txt", root=repo_root()
        )
        missing_symbol_notice = _synthetic_legal_file_bytes("NOTICE").replace(
            b"DRAFT2020_12_META_FORMAT_ASSERTION_JSON", b"OMITTED_SYMBOL"
        )
        # Wrong-section fault: move `net_split_host_port` block from Section 5 to end of file
        raw_notice_text = _synthetic_legal_file_bytes("NOTICE").decode("utf-8")
        split_line = (
            "  - `net_split_host_port` is adapted from Go 1.23.4 `src/net/ipsock.go`\n"
            "    (`SplitHostPort`).\n"
        )
        assert split_line in raw_notice_text, "expected net_split_host_port block in NOTICE"
        wrong_section_notice = (
            raw_notice_text.replace(split_line, "", 1) + "\n" + split_line
        ).encode("utf-8")
        # Wrong-upstream-path fault in NOTICE
        wrong_path_notice = _synthetic_legal_file_bytes("NOTICE").replace(
            b"src/net/ipsock.go", b"src/net/wrong_path.go"
        )
        # Missing 2004 Sun fdlibm notice fault in NOTICE and math_struct.mbt
        missing_2004_sun_notice = _synthetic_legal_file_bytes("NOTICE").replace(
            b"Copyright (C) 2004 by Sun Microsystems, Inc.",
            b"Copyright (C) 1993 by Sun Microsystems, Inc.",
        )
        missing_2004_sun_math = _synthetic_legal_file_bytes(
            "builtins/math_struct.mbt"
        ).replace(b"Copyright (C) 2004 by Sun Microsystems, Inc.", b"// omitted 2004 notice")
        giles_reintroduced_math = _synthetic_legal_file_bytes("builtins/math_struct.mbt") + (
            b"\nfn mth_giles_erfinv_init(x : Double) -> Double { x }\n"
        )
        missing_single_math_path = _synthetic_legal_file_bytes(
            "builtins/math_struct.mbt"
        ).replace(b"src/math/big/int.go", b"src/math/omitted.go")
        drifted_metaschema_json = _synthetic_legal_file_bytes(
            "codec/json_schema_metaschema.mbt"
        ).replace(b'"Format vocabulary meta-schema for assertion results"', b'"Drifted title"', 1)
        ok_readme = "# CueSmith\n" + _synthetic_readme_legal_footer()
        rel_ver = read_release_version(repo_root())
        tag_ver = f"v{rel_ver}"
        missing_notice_url = ok_readme.replace(
            f"https://github.com/BigSaltyMan/cuesmith/blob/{tag_ver}/NOTICE",
            "https://github.com/BigSaltyMan/cuesmith/blob/master/NOTICE",
        )

        duplicate_section_notice = (
            raw_notice_text
            + "\n"
            + "=" * 80
            + "\n5. Duplicate Go attribution section\n"
            + "=" * 80
            + "\n"
        ).encode("utf-8")

        baseline_readme_result = AuditSectionResult(name="baseline_legal_links")
        _audit_readme_content(
            "README.md",
            ok_readme,
            None,
            baseline_readme_result,
            expected_version=rel_ver,
        )
        if not baseline_readme_result.passed:
            st13.fail(
                f"baseline ok_readme unexpectedly failed _audit_readme_content: "
                f"{baseline_readme_result.errors}"
            )

        mutable_master_notice_url = (
            "https://github.com/BigSaltyMan/cuesmith/blob/master/NOTICE"
        )
        mutable_extra_readme = (
            ok_readme
            + f"\n[Mutable notice]({mutable_master_notice_url})\n"
        )

        mixed_result = AuditSectionResult(name="mixed_legal_links")
        _audit_readme_content(
            "README.md",
            mutable_extra_readme,
            None,
            mixed_result,
            expected_version=rel_ver,
        )
        if mixed_result.passed:
            st13.fail("README containing both pinned and mutable NOTICE links passed")
        if not any(
            "non-release legal link" in err and mutable_master_notice_url in err
            for err in mixed_result.errors
        ):
            st13.fail(
                f"mixed pinned+mutable NOTICE link was not rejected for the expected reason: "
                f"{mixed_result.errors}"
            )

        for mutable_url in (
            "https://github.com/BigSaltyMan/cuesmith/blob/refs/heads/master/NOTICE",
            "https://raw.githubusercontent.com/BigSaltyMan/cuesmith/master/NOTICE",
            "https://raw.githubusercontent.com/BigSaltyMan/cuesmith/release/current/LICENSE",
        ):
            extra_result = AuditSectionResult(name="mutable_legal_reference")
            _audit_readme_content(
                "README.md",
                ok_readme + f"\n[Mutable]({mutable_url})\n",
                None,
                extra_result,
                expected_version=rel_ver,
            )
            if extra_result.passed:
                st13.fail(
                    f"README accepted mutable legal reference: {mutable_url}"
                )
            if not any(
                "non-release legal link" in err and mutable_url in err
                for err in extra_result.errors
            ):
                st13.fail(
                    f"mutable legal link {mutable_url!r} was not rejected for the expected reason: "
                    f"{extra_result.errors}"
                )

        # Baseline git archive TAR passes; single-fault truncations/deletions/README failures name file
        base_tar_13 = _build_synthetic_tar(
            [
                (req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, "")
                for req in REQUIRED_GIT_ARCHIVE_FILES
            ]
        )
        res_tar_ok = AuditSectionResult(name="tar_legal_ok")
        audit_git_archive_tar(base_tar_13, res_tar_ok)
        if not res_tar_ok.passed:
            st13.fail(f"baseline TAR unexpectedly failed: {res_tar_ok.errors}")

        common_faults: tuple[tuple[str, bytes], ...] = (
            ("LICENSE", two_line_apache),
            *((rel_lic, b"Truncated license\n") for rel_lic in REQUIRED_LICENSE_PATHS),
            ("NOTICE", truncated_notice.encode("utf-8")),
            ("NOTICE", unicode_only_notice),
            ("NOTICE", missing_symbol_notice),
            ("NOTICE", wrong_section_notice),
            ("NOTICE", wrong_path_notice),
            ("NOTICE", missing_2004_sun_notice),
            ("NOTICE", duplicate_section_notice),
            ("eval/regex_unicode.mbt", truncated_regex_ucd.encode("utf-8")),
            ("codec/json_schema_idna_tables.mbt", truncated_regex_ucd.encode("utf-8")),
            ("builtins/html_entities.mbt", b"// WHATWG\nlet x = 1\n"),
            ("builtins/html.mbt", b"// missing attribution\nlet x = 1\n"),
            ("builtins/strings.mbt", b"// missing attribution\nlet x = 1\n"),
            ("builtins/strconv.mbt", b"// missing attribution\nlet x = 1\n"),
            ("builtins/net_time_regexp.mbt", b"// missing attribution\nlet x = 1\n"),
            ("builtins/uuid.mbt", b"// missing attribution\nlet x = 1\n"),
            ("builtins/math_struct.mbt", b"// missing attribution\nlet x = 1\n"),
            ("builtins/math_struct.mbt", missing_single_math_path),
            ("builtins/math_struct.mbt", missing_2004_sun_math),
            ("builtins/math_struct.mbt", giles_reintroduced_math),
            ("codec/json_schema_idna.mbt", b"// missing attribution\nlet x = 1\n"),
            ("codec/json_schema_metaschema.mbt", b"// JSON Schema\nlet x = 1\n"),
            ("codec/json_schema_metaschema.mbt", drifted_metaschema_json),
            ("codec/json_schema_wbtest.mbt", b"// missing attribution\nlet x = 1\n"),
            ("codec/json_schema_test.mbt", b"// missing attribution\nlet x = 1\n"),
            ("cli/cli_test.mbt", b"// missing attribution\nlet x = 1\n"),
        )
        git_only_faults: tuple[tuple[str, bytes], ...] = (
            ("scripts/test_cli_native.py", b"# missing attribution\n"),
        )

        for rel_path, bad_bytes in (
            *common_faults,
            *git_only_faults,
            ("README.zh-CN.md", missing_notice_url.encode("utf-8")),
        ):
            fault_tar = _build_synthetic_tar(
                [
                    (
                        req,
                        bad_bytes if req == rel_path else _synthetic_legal_file_bytes(req),
                        tarfile.REGTYPE,
                        "",
                    )
                    for req in REQUIRED_GIT_ARCHIVE_FILES
                ]
            )
            res_f = AuditSectionResult(name=f"tar_fault_{rel_path}")
            audit_git_archive_tar(fault_tar, res_f)
            if res_f.passed:
                st13.fail(f"TAR with faulty {rel_path} unexpectedly passed Audit 1")
            if not any(rel_path in e for e in res_f.errors):
                st13.fail(f"TAR error for faulty {rel_path} did not name path: {res_f.errors}")
            if rel_path == "README.zh-CN.md" and not any(
                "README.zh-CN.md" in e and "NOTICE" in e for e in res_f.errors
            ):
                st13.fail(
                    f"TAR error for README.zh-CN.md missing NOTICE URL did not mention NOTICE: {res_f.errors}"
                )

        # Tracked in HEAD (committed) yet omitted by git archive (e.g. export-ignore) MUST fail even with allow_dirty=True
        omitted_notice_tar = _build_synthetic_tar(
            [
                (req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, "")
                for req in REQUIRED_GIT_ARCHIVE_FILES
                if req != "NOTICE"
            ]
        )
        committed_all = set(REQUIRED_GIT_ARCHIVE_FILES)
        res_export_ignored = AuditSectionResult(name="tar_committed_omitted_notice")
        audit_git_archive_tar(
            omitted_notice_tar,
            res_export_ignored,
            allow_dirty=True,
            worktree_set=committed_all,
            head_committed_set=committed_all,
        )
        if res_export_ignored.passed:
            st13.fail("tracked-in-HEAD NOTICE omitted from TAR unexpectedly passed with allow_dirty=True")
        if not any("NOTICE" in e and "tracked in HEAD" in e for e in res_export_ignored.errors):
            st13.fail(f"expected tracked-in-HEAD omission error for NOTICE: {res_export_ignored.errors}")

        # Baseline Mooncakes ZIP passes; single-fault failures name offending path
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_legal_zip_") as tmp:
            ok_zip = Path(tmp) / "ok.zip"
            with zipfile.ZipFile(ok_zip, "w") as zf:
                for req in REQUIRED_PKG_FILES:
                    zi = zipfile.ZipInfo(req)
                    zi.external_attr = (stat.S_IFREG | 0o644) << 16
                    zf.writestr(zi, _synthetic_legal_file_bytes(req))
            res_zip_ok = AuditSectionResult(name="zip_legal_ok")
            audit_mooncakes_zip(ok_zip, listed_files=None, res=res_zip_ok)
            if not res_zip_ok.passed:
                st13.fail(f"baseline Mooncakes ZIP unexpectedly failed: {res_zip_ok.errors}")

            for rel_path, bad_bytes in (
                *common_faults,
                ("README.zh-CN.md", missing_notice_url.encode("utf-8")),
            ):
                bad_z = Path(tmp) / f"bad_{rel_path.replace('/', '_')}_{len(bad_bytes)}.zip"
                with zipfile.ZipFile(bad_z, "w") as zf:
                    for req in REQUIRED_PKG_FILES:
                        zi = zipfile.ZipInfo(req)
                        zi.external_attr = (stat.S_IFREG | 0o644) << 16
                        zf.writestr(
                            zi,
                            bad_bytes if req == rel_path else _synthetic_legal_file_bytes(req),
                        )
                res_zf = AuditSectionResult(name=f"zip_fault_{rel_path}")
                audit_mooncakes_zip(bad_z, listed_files=None, res=res_zf)
                if res_zf.passed:
                    st13.fail(f"ZIP with faulty {rel_path} unexpectedly passed Audit 2")
                if not any(rel_path in e for e in res_zf.errors):
                    st13.fail(f"ZIP error for faulty {rel_path} did not name path: {res_zf.errors}")
                if rel_path == "README.zh-CN.md" and not any(
                    "README.zh-CN.md" in e and "NOTICE" in e for e in res_zf.errors
                ):
                    st13.fail(
                        f"ZIP error for README.zh-CN.md missing NOTICE URL did not mention NOTICE: {res_zf.errors}"
                    )

        # Audit 3: README.zh-CN.md missing URL and faulty legal files in working tree
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_zh_link_") as tmp:
            troot = Path(tmp)
            _create_minimal_audit3_repo(troot, ok_readme, missing_notice_url)
            res_zh, _ = audit_metadata_and_links(troot)
            if res_zh.passed:
                st13.fail("README.zh-CN.md missing NOTICE link unexpectedly passed Audit 3")
            if not any("README.zh-CN.md" in e and "NOTICE" in e for e in res_zh.errors):
                st13.fail(f"missing expected README.zh-CN.md NOTICE link error: {res_zh.errors}")

        for rel_path, bad_bytes in (*common_faults, *git_only_faults):
            with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_wt_lic_") as tmp:
                troot = Path(tmp)
                _create_minimal_audit3_repo(troot, ok_readme, ok_readme)
                (troot / rel_path).write_bytes(bad_bytes)
                res_wt, _ = audit_metadata_and_links(troot)
                if res_wt.passed:
                    st13.fail(f"working tree with faulty {rel_path} unexpectedly passed Audit 3")
                if not any(rel_path in e for e in res_wt.errors):
                    st13.fail(f"Audit 3 error for {rel_path} did not name path: {res_wt.errors}")
    except Exception as exc:
        st13.fail(f"unexpected exception: {exc}")
    cases.append(st13)

    # Self-test 14: Independent single-fault version parity across all 7+ version sites
    st14 = AuditSectionResult(name="self_test_14_version_parity_single_fault_injection")
    try:
        rel_ver = read_release_version(repo_root())
        wrong_ver = "9.9.9" if rel_ver != "9.9.9" else "8.8.8"
        ok_readme = "# CueSmith\n" + _synthetic_readme_legal_footer()

        # Baseline passes all version sites
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_ver_ok_") as tmp:
            troot = Path(tmp)
            _create_minimal_audit3_repo(troot, ok_readme, ok_readme, version=rel_ver)
            r_ok, got_v = audit_metadata_and_links(troot)
            if not r_ok.passed or got_v != rel_ver:
                st14.fail(f"baseline Audit 3 version parity failed: {r_ok.errors}")
            expected_sites = {
                "cli/cli.mbt",
                "cli/cli_test.mbt",
                "compat/compat.mbt",
                "lsp/server.mbt",
                "examples/basic-vet/moon.mod",
                "examples/lib-modsys-graph/moon.mod",
                "examples/lib-schema-diff/moon.mod",
                "scripts/test_cli_native.py",
                "CHANGELOG.md",
            }
            got_sites = set(r_ok.details.get("version_sites_verified", []))
            if got_sites != expected_sites:
                st14.fail(f"unexpected version_sites_verified: got {got_sites!r}, expected {expected_sites!r}")

        def _inject_and_assert(rel_path: str, mutate_fn, expected_substr: str) -> None:
            with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_ver_fault_") as tmp:
                troot = Path(tmp)
                _create_minimal_audit3_repo(troot, ok_readme, ok_readme, version=rel_ver)
                mutate_fn(troot / rel_path)
                r_bad, _ = audit_metadata_and_links(troot)
                if r_bad.passed:
                    st14.fail(f"version fault in {rel_path} unexpectedly passed Audit 3")
                if not any(expected_substr in e for e in r_bad.errors):
                    st14.fail(
                        f"version fault in {rel_path} missing expected error {expected_substr!r}: {r_bad.errors}"
                    )

        _inject_and_assert(
            "cli/cli.mbt",
            lambda p: p.write_text(f'const VERSION = "cuesmith {wrong_ver}\\n"\n', encoding="utf-8"),
            "cli/cli.mbt",
        )
        _inject_and_assert(
            "cli/cli_test.mbt",
            lambda p: p.write_text(
                p.read_text(encoding="utf-8").replace(
                    f'assert_eq(env2.stdout.to_string(), "cuesmith {rel_ver}\\n")',
                    f'assert_eq(env2.stdout.to_string(), "cuesmith {wrong_ver}\\n")',
                ),
                encoding="utf-8",
            ),
            "cli/cli_test.mbt",
        )
        _inject_and_assert(
            "compat/compat.mbt",
            lambda p: p.write_text(
                p.read_text(encoding="utf-8").replace(f'"{rel_ver}"', f'"{wrong_ver}"'),
                encoding="utf-8",
            ),
            "compat/compat.mbt",
        )
        _inject_and_assert(
            "lsp/server.mbt",
            lambda p: p.write_text(
                p.read_text(encoding="utf-8").replace(f'"{rel_ver}"', f'"{wrong_ver}"'),
                encoding="utf-8",
            ),
            "lsp/server.mbt",
        )
        for ex_mod_rel in (
            "examples/basic-vet/moon.mod",
            "examples/lib-modsys-graph/moon.mod",
            "examples/lib-schema-diff/moon.mod",
        ):
            _inject_and_assert(
                ex_mod_rel,
                lambda p: p.write_text(
                    p.read_text(encoding="utf-8").replace(f"@{rel_ver}", f"@{wrong_ver}"),
                    encoding="utf-8",
                ),
                ex_mod_rel,
            )
        _inject_and_assert(
            "scripts/test_cli_native.py",
            lambda p: p.write_text(
                p.read_text(encoding="utf-8").replace(
                    f'b"cuesmith {rel_ver}\\n"', f'b"cuesmith {wrong_ver}\\n"'
                ),
                encoding="utf-8",
            ),
            "scripts/test_cli_native.py",
        )
        _inject_and_assert(
            "CHANGELOG.md",
            lambda p: p.write_text(
                f"## [{wrong_ver}] - 2026-12-31\n\n## [{rel_ver}] - 2026-12-15\n",
                encoding="utf-8",
            ),
            "CHANGELOG.md",
        )
        # README tag-pinned links must track moon.mod version (not hardcoded repo version)
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_ver_readme_") as tmp:
            troot = Path(tmp)
            _create_minimal_audit3_repo(troot, ok_readme, ok_readme, version=wrong_ver)
            r_rm, _ = audit_metadata_and_links(troot)
            if r_rm.passed:
                st14.fail("README links pinned to stale version unexpectedly passed when moon.mod bumped")
            if not any("README.md" in e and f"v{wrong_ver}" in e for e in r_rm.errors):
                st14.fail(f"expected README.md tag mismatch for v{wrong_ver}: {r_rm.errors}")

        # Archive-level version checks (N4): missing version, invalid SemVer, and version mismatch
        # must fail closed in BOTH TAR and ZIP audits (no silent fallback to working-tree version).
        for case_label, mod_bytes, exp_ver_arg, expect_sub in (
            (
                "missing_version",
                f'name = "{EXPECTED_MODULE_NAME}"\nlicense = "{EXPECTED_LICENSE}"\n'.encode("utf-8"),
                rel_ver,
                "missing or invalid SemVer version",
            ),
            (
                "invalid_semver",
                f'name = "{EXPECTED_MODULE_NAME}"\nversion = "not-a-semver"\nlicense = "{EXPECTED_LICENSE}"\n'.encode("utf-8"),
                rel_ver,
                "missing or invalid SemVer version",
            ),
            (
                "version_mismatch",
                f'name = "{EXPECTED_MODULE_NAME}"\nversion = "{wrong_ver}"\nlicense = "{EXPECTED_LICENSE}"\n'.encode("utf-8"),
                rel_ver,
                f"!= expected {rel_ver!r}",
            ),
        ):
            bad_ver_tar = _build_synthetic_tar(
                [
                    (
                        req,
                        mod_bytes
                        if req == "moon.mod"
                        else _synthetic_legal_file_bytes(
                            req,
                            version=(wrong_ver if case_label == "version_mismatch" else rel_ver),
                        ),
                        tarfile.REGTYPE,
                        "",
                    )
                    for req in REQUIRED_GIT_ARCHIVE_FILES
                ]
            )
            res_t = AuditSectionResult(name=f"tar_ver_{case_label}")
            audit_git_archive_tar(bad_ver_tar, res_t, expected_version=exp_ver_arg)
            if res_t.passed or not any(expect_sub in e for e in res_t.errors):
                st14.fail(
                    f"TAR archive {case_label} did not fail with {expect_sub!r}: {res_t.errors}"
                )

            with tempfile.TemporaryDirectory(prefix=f"cuesmith_selftest_zip_ver_{case_label}_") as tmp:
                bad_ver_zip = Path(tmp) / "bad_ver.zip"
                with zipfile.ZipFile(bad_ver_zip, "w") as zf:
                    for req in REQUIRED_PKG_FILES:
                        zi = zipfile.ZipInfo(req)
                        zi.external_attr = (stat.S_IFREG | 0o644) << 16
                        zf.writestr(
                            zi,
                            mod_bytes
                            if req == "moon.mod"
                            else _synthetic_legal_file_bytes(
                                req,
                                version=(wrong_ver if case_label == "version_mismatch" else rel_ver),
                            ),
                        )
                res_z = AuditSectionResult(name=f"zip_ver_{case_label}")
                audit_mooncakes_zip(
                    bad_ver_zip,
                    listed_files=None,
                    res=res_z,
                    expected_version=exp_ver_arg,
                )
                if res_z.passed or not any(expect_sub in e for e in res_z.errors):
                    st14.fail(
                        f"ZIP archive {case_label} did not fail with {expect_sub!r}: {res_z.errors}"
                    )
    except Exception as exc:
        st14.fail(f"unexpected exception: {exc}")
    cases.append(st14)

    # Self-test 15: Synthetic archive & isolated .mbti fault regressions
    st15 = AuditSectionResult(name="self_test_15_synthetic_archive_and_mbti_fault_regressions")
    try:
        # 15a: Leaked forbidden file in Mooncakes ZIP rejected
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_leak_") as tmp:
            leak_zip = Path(tmp) / "leak.zip"
            with zipfile.ZipFile(leak_zip, "w") as zf:
                for req in REQUIRED_PKG_FILES:
                    zi = zipfile.ZipInfo(req)
                    zi.external_attr = (stat.S_IFREG | 0o644) << 16
                    zf.writestr(zi, _synthetic_legal_file_bytes(req))
                zi_leak = zipfile.ZipInfo("PLAN_DEC2026.md")
                zi_leak.external_attr = (stat.S_IFREG | 0o644) << 16
                zf.writestr(zi_leak, b"# secret plan\n")
            res_leak = AuditSectionResult(name="zip_leak")
            audit_mooncakes_zip(leak_zip, listed_files=None, res=res_leak)
            if res_leak.passed or not any("PLAN_DEC2026.md" in e for e in res_leak.errors):
                st15.fail(f"leaked PLAN_DEC2026.md in ZIP was not rejected: {res_leak.errors}")

        # 15b: Missing required examples or registry consumer script in Git archive rejected
        for req_target in (
            "examples/basic-vet/main.mbt",
            "examples/lib-modsys-graph/main.mbt",
            "examples/lib-schema-diff/main.mbt",
            "scripts/verify_registry_consumer.py",
        ):
            missing_ex_tar = _build_synthetic_tar(
                [
                    (req, _synthetic_legal_file_bytes(req), tarfile.REGTYPE, "")
                    for req in REQUIRED_GIT_ARCHIVE_FILES
                    if req != req_target
                ]
            )
            res_ex = AuditSectionResult(name=f"tar_missing_{req_target}")
            audit_git_archive_tar(missing_ex_tar, res_ex)
            if res_ex.passed or not any(req_target in e for e in res_ex.errors):
                st15.fail(f"missing required {req_target} in TAR was not rejected: {res_ex.errors}")

        # 15c: Tampered .mbti detected by snapshot_mbti_files in isolated temp copy
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_mbti_") as tmp:
            mroot = Path(tmp)
            mbti_file = mroot / "pkg.generated.mbti"
            mbti_file.write_text("package \"BigSaltyMan/cuesmith\"\n", encoding="utf-8")
            snap_before = snapshot_mbti_files(mroot)
            mbti_file.write_text("package \"BigSaltyMan/cuesmith\"\npub fn leaked() -> Unit\n", encoding="utf-8")
            snap_after = snapshot_mbti_files(mroot)
            if snap_before == snap_after:
                st15.fail("snapshot_mbti_files failed to detect tampered .mbti file")

        # 15d: Staged .mbti drift is caught by `git diff --exit-code HEAD -- *.mbti`
        with tempfile.TemporaryDirectory(prefix="cuesmith_selftest_staged_mbti_") as tmp:
            groot = Path(tmp)
            run_cmd(["git", "init", "-q"], cwd=groot)
            run_cmd(["git", "config", "user.email", "audit@example.com"], cwd=groot)
            run_cmd(["git", "config", "user.name", "Audit"], cwd=groot)
            (groot / "pkg.generated.mbti").write_text('package "BigSaltyMan/cuesmith"\n', encoding="utf-8")
            run_cmd(["git", "add", "pkg.generated.mbti"], cwd=groot)
            run_cmd(["git", "commit", "-q", "-m", "init"], cwd=groot)
            (groot / "pkg.generated.mbti").write_text(
                'package "BigSaltyMan/cuesmith"\npub fn staged_drift() -> Unit\n',
                encoding="utf-8",
            )
            run_cmd(["git", "add", "pkg.generated.mbti"], cwd=groot)
            # Plain `git diff` misses staged changes; `git diff --exit-code HEAD` catches them
            staged_check = run_cmd(["git", "diff", "--exit-code", "HEAD", "--", "*.mbti"], cwd=groot)
            if staged_check.returncode == 0:
                st15.fail("git diff --exit-code HEAD failed to detect staged .mbti drift")
    except Exception as exc:
        st15.fail(f"unexpected exception: {exc}")
    cases.append(st15)

    elapsed = time.monotonic() - t0
    overall_ok = all(c.passed for c in cases)
    if json_output:
        print(
            json.dumps(
                sanitize_for_json(
                    {
                        "ok": overall_ok,
                        "self_test": True,
                        "elapsed_seconds": round(elapsed, 3),
                        "tests": [c.to_dict() for c in cases],
                    }
                ),
                indent=2,
            )
        )
    else:
        for c in cases:
            status = "PASS" if c.passed else "FAIL"
            print(f"[{status}] {sanitize_surrogates(c.name)}")
            for w in c.warnings:
                print(f"  WARN: {sanitize_surrogates(w)}")
            for e in c.errors:
                print(f"  ERROR: {sanitize_surrogates(e)}")
        summary = "ALL SELF-TESTS PASSED" if overall_ok else "SELF-TESTS FAILED"
        print(
            f"\n{summary} ({sum(1 for c in cases if c.passed)}/{len(cases)} passed in {elapsed:.2f}s)"
        )
    return 0 if overall_ok else 1


def print_human_report(results: list[AuditSectionResult], elapsed: float) -> None:
    for r in results:
        status = "PASS" if r.passed else "FAIL"
        print(f"[{status}] {sanitize_surrogates(r.name)}")
        for w in r.warnings:
            print(f"  WARN: {sanitize_surrogates(w)}")
        for e in r.errors:
            print(f"  ERROR: {sanitize_surrogates(e)}")
    all_ok = all(r.passed for r in results)
    summary = "ALL RELEASE AUDITS PASSED" if all_ok else "RELEASE AUDIT FAILED"
    print(f"\n{summary} ({sum(1 for r in results if r.passed)}/{len(results)} passed in {elapsed:.2f}s)")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run the CueSmith dual-artifact Clean-Source & Mooncakes release audit."
    )
    parser.add_argument(
        "--allow-dirty",
        action="store_true",
        help="Allow running on an uncommitted git worktree (local dev mode).",
    )
    parser.add_argument(
        "--skip-consumer-tests",
        action="store_true",
        help="Skip isolated 3-target consumer build/run tests from the unpacked Mooncakes zip.",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Emit machine-readable JSON audit report to stdout.",
    )
    parser.add_argument(
        "--verify-remote",
        action="store_true",
        help="Fetch live raw GitHub tag URLs (v<version>) and verify byte-for-byte SHA-256 match with LICENSE, NOTICE, and LICENSES/*.txt.",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run built-in self-tests for archive symlink rejection, isolated packaging, link parsing, and NUL git paths.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests(json_output=args.json)

    root = repo_root()
    t0 = time.monotonic()

    audit_1 = audit_git_archive(root, allow_dirty=args.allow_dirty)
    audit_3, version = audit_metadata_and_links(root)
    audit_2 = audit_mooncakes_package(
        root,
        version=version or "0.1.0",
        skip_consumer_tests=args.skip_consumer_tests,
        allow_dirty=args.allow_dirty,
    )
    audit_4 = audit_fmt_and_mbti_drift(root, allow_dirty=args.allow_dirty)

    results = [audit_1, audit_2, audit_3, audit_4]
    if args.verify_remote:
        results.append(audit_remote_release_urls(root, version or read_release_version(root)))
    elapsed = time.monotonic() - t0
    overall_ok = all(r.passed for r in results)

    if args.json:
        payload = {
            "ok": overall_ok,
            "version": version,
            "allow_dirty": args.allow_dirty,
            "skip_consumer_tests": args.skip_consumer_tests,
            "elapsed_seconds": round(elapsed, 3),
            "audits": [r.to_dict() for r in results],
        }
        print(json.dumps(sanitize_for_json(payload), indent=2))
    else:
        print_human_report(results, elapsed)

    return 0 if overall_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
