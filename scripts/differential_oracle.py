#!/usr/bin/env python3
"""Differential oracle and self-check harness for CueSmith vs official CUE CLI.

Zero external dependencies (Python 3 standard library only).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from collections.abc import Iterable
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from pathlib import Path, PurePosixPath, PureWindowsPath
from typing import Any


USAGE_IO_ERROR_MARKERS = (
    "flag provided",
    "unknown flag",
    "unknown command",
    "no such file",
    "cannot find",
    "cannot open",
    "does not exist",
    "system cannot find",
    "is a directory",
    "invalid path",
    "stdin cannot be specified",
)

FORMAT_PREFIXES = ("cue:", "json:", "yaml:")


@dataclass
class VectorOutcome:
    passed: bool
    detail: str
    semantic_diff: bool = False
    runtime_fault: bool = False
    did_official_compare: bool = False


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _reject_nonstandard_json_constant(token: str) -> Any:
    raise ValueError(f"non-standard JSON constant not allowed: {token!r}")


def _reject_duplicate_json_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for k, v in pairs:
        if k in out:
            raise ValueError(f"duplicate JSON object key not allowed: {k!r}")
        out[k] = v
    return out


def parse_json_strict(text: str) -> Any:
    return json.loads(
        text,
        parse_float=Decimal,
        parse_int=Decimal,
        parse_constant=_reject_nonstandard_json_constant,
        object_pairs_hook=_reject_duplicate_json_keys,
    )


def _is_json_number(v: Any) -> bool:
    return not isinstance(v, bool) and isinstance(v, (int, Decimal))


def _is_json_int(v: Any) -> bool:
    if isinstance(v, bool):
        return False
    if isinstance(v, int):
        return True
    if isinstance(v, Decimal):
        return v.is_finite() and v == int(v)
    return False


def _to_finite_decimal(v: Any) -> Decimal | None:
    if isinstance(v, bool):
        return None
    try:
        d = v if isinstance(v, Decimal) else Decimal(v)
    except (InvalidOperation, ValueError, TypeError):
        return None
    if not d.is_finite():
        return None
    return d


def json_equal_strict(a: Any, b: Any) -> bool:
    """Strict typed JSON equality using exact Decimal math (no bool/int conflation)."""
    if type(a) is bool or type(b) is bool:
        return type(a) is bool and type(b) is bool and a is b
    if a is None or b is None:
        return a is None and b is None
    if type(a) is str or type(b) is str:
        return type(a) is str and type(b) is str and a == b
    if _is_json_number(a) or _is_json_number(b):
        if not (_is_json_number(a) and _is_json_number(b)):
            return False
        da = _to_finite_decimal(a)
        db = _to_finite_decimal(b)
        if da is None or db is None:
            return False
        return da == db
    if type(a) is list or type(b) is list:
        if not (type(a) is list and type(b) is list):
            return False
        if len(a) != len(b):
            return False
        return all(json_equal_strict(x, y) for x, y in zip(a, b))
    if type(a) is dict or type(b) is dict:
        if not (type(a) is dict and type(b) is dict):
            return False
        if a.keys() != b.keys():
            return False
        return all(json_equal_strict(a[k], b[k]) for k in a)
    return False


def explain_json_diff(a: Any, b: Any, path: str = "$") -> str:
    if type(a) is bool or type(b) is bool:
        if not (type(a) is bool and type(b) is bool and a is b):
            return f"{path}: bool/type mismatch: {a!r} ({type(a).__name__}) != {b!r} ({type(b).__name__})"
        return ""
    if a is None or b is None:
        if not (a is None and b is None):
            return f"{path}: null/type mismatch: {a!r} != {b!r}"
        return ""
    if type(a) is str or type(b) is str:
        if not (type(a) is str and type(b) is str and a == b):
            return f"{path}: string mismatch: {a!r} != {b!r}"
        return ""
    if _is_json_number(a) or _is_json_number(b):
        if not (_is_json_number(a) and _is_json_number(b)):
            return f"{path}: type mismatch: {a!r} ({type(a).__name__}) != {b!r} ({type(b).__name__})"
        da = _to_finite_decimal(a)
        db = _to_finite_decimal(b)
        if da is None or db is None:
            return f"{path}: non-finite number: {a!r} vs {b!r}"
        if da != db:
            return f"{path}: number mismatch: {da} != {db}"
        return ""
    if type(a) is list and type(b) is list:
        if len(a) != len(b):
            return f"{path}: list length mismatch: {len(a)} != {len(b)}"
        for i, (x, y) in enumerate(zip(a, b)):
            d = explain_json_diff(x, y, f"{path}[{i}]")
            if d:
                return d
        return ""
    if type(a) is dict and type(b) is dict:
        only_a = sorted(set(a.keys()) - set(b.keys()))
        only_b = sorted(set(b.keys()) - set(a.keys()))
        if only_a or only_b:
            return f"{path}: object keys mismatch: only_left={only_a}, only_right={only_b}"
        for k in sorted(a.keys()):
            d = explain_json_diff(a[k], b[k], f"{path}.{k}")
            if d:
                return d
        return ""
    return f"{path}: type mismatch: {type(a).__name__} != {type(b).__name__}"


class CmdResult:
    __slots__ = (
        "cmd",
        "returncode",
        "stdout",
        "stderr",
        "timed_out",
        "stdout_utf8_error",
        "stderr_utf8_error",
    )

    def __init__(
        self,
        cmd: list[str],
        returncode: int,
        stdout: str,
        stderr: str,
        timed_out: bool = False,
        stdout_utf8_error: str | None = None,
        stderr_utf8_error: str | None = None,
    ) -> None:
        self.cmd = cmd
        self.returncode = returncode
        self.stdout = stdout
        self.stderr = stderr
        self.timed_out = timed_out
        self.stdout_utf8_error = stdout_utf8_error
        self.stderr_utf8_error = stderr_utf8_error


def _decode_stream_strict(
    raw: bytes | None, stream_name: str
) -> tuple[str, str | None]:
    if not raw:
        return "", None
    try:
        return raw.decode("utf-8", errors="strict"), None
    except UnicodeDecodeError as exc:
        return (
            raw.decode("utf-8", errors="replace"),
            f"invalid UTF-8 on {stream_name}: {exc}",
        )


def _decode_stdout_strict(raw: bytes | None) -> tuple[str, str | None]:
    return _decode_stream_strict(raw, "stdout")


def run_tool(
    cmd: list[str],
    *,
    cwd: Path,
    timeout: float,
    stdin_text: str | None = None,
) -> CmdResult:
    stdin_bytes = stdin_text.encode("utf-8") if stdin_text is not None else None
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(cwd),
            input=stdin_bytes,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
        stdout_str, stdout_utf8_err = _decode_stream_strict(proc.stdout, "stdout")
        stderr_str, stderr_utf8_err = _decode_stream_strict(proc.stderr, "stderr")
        return CmdResult(
            cmd=cmd,
            returncode=proc.returncode,
            stdout=stdout_str,
            stderr=stderr_str,
            timed_out=False,
            stdout_utf8_error=stdout_utf8_err,
            stderr_utf8_error=stderr_utf8_err,
        )
    except subprocess.TimeoutExpired as exc:
        raw_out = exc.stdout if isinstance(exc.stdout, bytes) else (
            exc.stdout.encode("utf-8", errors="replace") if isinstance(exc.stdout, str) else b""
        )
        raw_err = exc.stderr if isinstance(exc.stderr, bytes) else (
            exc.stderr.encode("utf-8", errors="replace") if isinstance(exc.stderr, str) else b""
        )
        out = raw_out.decode("utf-8", errors="replace")
        err = raw_err.decode("utf-8", errors="replace")
        return CmdResult(
            cmd=cmd,
            returncode=-999,
            stdout=out,
            stderr=err,
            timed_out=True,
            stdout_utf8_error=None,
            stderr_utf8_error=None,
        )


def check_not_crashed(res: CmdResult, label: str) -> str | None:
    if res.timed_out:
        return f"{label}: timed out running {res.cmd}"
    if res.returncode < 0 or res.returncode > 2:
        return (
            f"{label}: abnormal exit/crash code {res.returncode} "
            f"(stderr={res.stderr.strip()!r})"
        )
    return None


def check_stdout_utf8(res: CmdResult, label: str) -> str | None:
    if res.stdout_utf8_error is not None:
        return f"{label}: {res.stdout_utf8_error}"
    return None


def check_output_utf8(res: CmdResult, label: str) -> str | None:
    out_err = check_stdout_utf8(res, label)
    if out_err is not None:
        return out_err
    if res.stderr_utf8_error is not None:
        return f"{label}: {res.stderr_utf8_error}"
    return None


def _args_have_flag(args: list[str], flag: str) -> bool:
    for tok in args:
        if tok == "--":
            break
        if tok == flag:
            return True
    return False


def is_vet_json_command(args_or_cmd: list[str], *, includes_bin: bool = False) -> bool:
    """Detect whether 'vet --json' is active from the actual argument list before '--'."""
    tokens = args_or_cmd[1:] if includes_bin else args_or_cmd
    if not tokens or tokens[0] != "vet":
        return False
    i = 1
    while i < len(tokens):
        tok = tokens[i]
        if tok == "--":
            break
        if tok in ("-d", "--schema"):
            if i + 1 < len(tokens) and tokens[i + 1] != "--":
                i += 2
            else:
                i += 1
            continue
        if tok == "--json":
            return True
        i += 1
    return False


def looks_like_usage_or_io_error(stderr: str) -> str | None:
    low = stderr.lower()
    for marker in USAGE_IO_ERROR_MARKERS:
        if marker in low:
            return marker
    return None


def _split_header_colon(line: str) -> tuple[str, str] | None:
    """Split a diagnostic line at the first unquoted ':' followed by whitespace or EOL."""
    n = len(line)
    i = 0
    in_quotes = False
    while i < n:
        ch = line[i]
        if in_quotes:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_quotes = False
            i += 1
            continue
        if ch == '"':
            in_quotes = True
            i += 1
            continue
        if ch == ":" and (i + 1 == n or line[i + 1] in (" ", "\t")):
            return line[:i], line[i + 1 :].lstrip(" \t")
        i += 1
    return None


PSEUDO_SOURCES = frozenset({"<stdin>", "-d", "-e", "-", "cue:-", "json:-", "yaml:-"})
LOCATION_PREFIX_RE = re.compile(r"^[^\"']+:\d+(?::\d+)?$")


def _normalize_source_path(raw: str) -> str:
    s = raw.replace("\\", "/")
    while s.startswith("./"):
        s = s[2:]
    return s


def _strip_format_prefix(raw: str) -> str:
    for pref in FORMAT_PREFIXES:
        if raw.startswith(pref):
            return raw[len(pref) :]
    return raw


def build_known_sources(
    file_keys: Iterable[str], input_args: Iterable[str] = ()
) -> set[str]:
    """Build the set of known input filenames and pseudo-sources for a test case."""
    sources: set[str] = set()
    for key in file_keys:
        if isinstance(key, str) and key:
            sources.add(key)
    for arg in input_args:
        if not isinstance(arg, str) or not arg:
            continue
        if arg == "-" or arg in PSEUDO_SOURCES:
            sources.add(arg)
            continue
        if arg.startswith("-"):
            continue
        sources.add(arg)
        stripped = _strip_format_prefix(arg)
        if stripped and stripped != "-":
            sources.add(stripped)
    return sources


def _looks_like_source_prefix(
    token: str, known_sources: Iterable[str] | None = None
) -> bool:
    """Return True only when a leading colon-delimited token matches a known input
    filename (exact, ./-normalized, or unambiguous basename), a known pseudo-source,
    or a file:line[:col] location prefix — never merely because of a file extension."""
    if not token or token.startswith('"'):
        return False
    if token in PSEUDO_SOURCES:
        return True
    if LOCATION_PREFIX_RE.match(token):
        return True
    if not known_sources:
        return False

    exact: set[str] = set()
    normalized: set[str] = set()
    basename_norms: dict[str, set[str]] = {}
    for src in known_sources:
        if not isinstance(src, str) or not src:
            continue
        exact.add(src)
        stripped = _strip_format_prefix(src)
        if stripped and stripped != "-":
            exact.add(stripped)
            norm = _normalize_source_path(stripped)
            if norm:
                normalized.add(norm)
                base = PurePosixPath(norm).name
                if base:
                    basename_norms.setdefault(base, set()).add(norm)

    unambiguous_basenames = {
        base for base, norms in basename_norms.items() if len(norms) == 1
    }

    cand = token
    if cand in exact:
        return True
    stripped_cand = _strip_format_prefix(cand)
    if stripped_cand != cand:
        if stripped_cand == "-":
            return True
        if stripped_cand in exact:
            return True
        cand = stripped_cand

    if '"' in cand:
        return False

    norm_cand = _normalize_source_path(cand)
    if norm_cand in normalized:
        return True
    if norm_cand in unambiguous_basenames:
        return True
    if (norm_cand.startswith("/") or re.match(r"^[A-Za-z]:/", norm_cand)) and any(
        norm_cand.endswith("/" + norm) for norm in normalized
    ):
        return True
    return False


def parse_cue_error_path(raw: str) -> list[str] | None:
    """Parse a CUE diagnostic field path (supporting quoted labels and dotted segments)."""
    if not raw:
        return None
    n = len(raw)
    pos = 0
    segments: list[str] = []
    while pos < n:
        if raw[pos] == '"':
            j = pos + 1
            while j < n:
                if raw[j] == "\\" and j + 1 < n:
                    j += 2
                    continue
                if raw[j] == '"':
                    break
                j += 1
            if j >= n or raw[j] != '"':
                return None
            quoted = raw[pos : j + 1]
            try:
                seg = json.loads(quoted)
            except ValueError:
                return None
            if not isinstance(seg, str):
                return None
            segments.append(seg)
            pos = j + 1
        else:
            start = pos
            while pos < n and raw[pos] != ".":
                ch = raw[pos]
                if not (ch.isalnum() or ch in ("_", "#", "$", "-")):
                    return None
                pos += 1
            if pos == start:
                return None
            segments.append(raw[start:pos])
        if pos < n:
            if raw[pos] != "." or pos + 1 >= n:
                return None
            pos += 1
    return segments if segments else None


def extract_diagnostic_paths(
    text: str,
    known_sources: Iterable[str] | None = None,
    *,
    is_cuesmith: bool | None = None,
) -> list[list[str]]:
    """Extract structured field paths from diagnostic header prefixes only (never message bodies)."""
    paths: list[list[str]] = []
    lines = text.splitlines()
    for idx, raw_line in enumerate(lines):
        if not raw_line or raw_line[0].isspace():
            continue
        line = raw_line.rstrip("\r")
        split1 = _split_header_colon(line)
        if split1 is None:
            continue
        head, rest = split1
        # Official `cue` never prepends a bare `<file>:` before `<field_path>:`;
        # its multi-line field diagnostics end with `:` followed by an indented
        # `    ./file:line:col` location line, and syntax/loader prefixes carry `:line[:col]`.
        has_indented_loc = (
            idx + 1 < len(lines)
            and bool(lines[idx + 1])
            and lines[idx + 1][0].isspace()
        )
        is_cue_field_header = (
            is_cuesmith is False or (is_cuesmith is None and line.endswith(":") and has_indented_loc)
        )
        is_loc_prefix = bool(re.match(r"^.+:\d+(?::\d+)?$", head))
        strip_prefix = (
            is_loc_prefix
            if is_cue_field_header
            else _looks_like_source_prefix(head, known_sources)
        )
        if strip_prefix:
            split2 = _split_header_colon(rest)
            if split2 is None:
                continue
            path_token, _msg = split2
        else:
            path_token = head
        segs = parse_cue_error_path(path_token)
        if segs:
            paths.append(segs)
    return paths


def _path_segments_match(expected_path: str, actual_segments: list[str]) -> bool:
    """Compare expected CUE path strictly as parsed path segments (never raw-string fallback)."""
    if not expected_path or not actual_segments:
        return False
    exp_segs = parse_cue_error_path(expected_path)
    if exp_segs is None:
        return False
    return (
        len(actual_segments) >= len(exp_segs)
        and actual_segments[: len(exp_segs)] == exp_segs
    )


def matches_structured_error_path(path_str: str, errors: list[Any]) -> bool:
    """Match an expected error path strictly against structured err['path'] segment arrays."""
    exp_segs = parse_cue_error_path(path_str)
    if exp_segs is None:
        return False
    for err in errors:
        if not isinstance(err, dict):
            continue
        raw_path = err.get("path")
        if isinstance(raw_path, list) and all(isinstance(s, str) for s in raw_path):
            actual_segs = [str(s) for s in raw_path]
            if (
                len(actual_segs) >= len(exp_segs)
                and actual_segs[: len(exp_segs)] == exp_segs
            ):
                return True
    return False


def matches_error_path(
    path_str: str,
    text: str,
    known_sources: Iterable[str] | None = None,
    *,
    is_cuesmith: bool | None = None,
) -> bool:
    """Match an expected error path ONLY against extracted diagnostic header path prefixes
    (exact or segment-aligned parent prefix), never against diagnostic message bodies or filenames."""
    return any(
        _path_segments_match(path_str, segs)
        for segs in extract_diagnostic_paths(text, known_sources, is_cuesmith=is_cuesmith)
    )


def _validate_vet_json_error_item(item: Any, idx: int) -> str | None:
    """Strictly validate one error object from cuesmith vet --json output."""
    if not isinstance(item, dict):
        return f"errors[{idx}] is not a JSON object: {item!r}"
    if "file" not in item or not isinstance(item["file"], str):
        return f"errors[{idx}] missing or invalid 'file' string: {item!r}"
    raw_path = item.get("path")
    if not isinstance(raw_path, list) or not all(isinstance(s, str) for s in raw_path):
        return f"errors[{idx}] missing or invalid 'path' string list: {item!r}"
    kind_val = item.get("kind")
    if not isinstance(kind_val, str) or not kind_val:
        return f"errors[{idx}] missing or invalid non-empty 'kind' string: {item!r}"
    msg_val = item.get("message")
    if not isinstance(msg_val, str) or not msg_val:
        return f"errors[{idx}] missing or invalid non-empty 'message' string: {item!r}"
    has_line = "line" in item
    has_col = "column" in item
    if has_line or has_col:
        if not (has_line and has_col):
            return (
                f"errors[{idx}] must include both 'line' and 'column' when span is present: "
                f"{item!r}"
            )
        if not (_is_json_int(item["line"]) and item["line"] >= 0):
            return f"errors[{idx}] invalid 'line' integer: {item!r}"
        if not (_is_json_int(item["column"]) and item["column"] >= 0):
            return f"errors[{idx}] invalid 'column' integer: {item!r}"
    return None


def classify_ok_failure(res: CmdResult, label: str) -> tuple[str | None, bool]:
    """Check an expected-ok CmdResult; returns (error_msg, is_runtime_fault)."""
    crash = check_not_crashed(res, label)
    if crash:
        return crash, True
    utf8_err = check_output_utf8(res, label)
    if utf8_err:
        return utf8_err, True
    if res.returncode != 0:
        if res.returncode == 2:
            return (
                f"{label}: runtime/usage/IO error (rc=2): {res.stderr.strip()}",
                True,
            )
        marker = looks_like_usage_or_io_error(res.stderr)
        if marker is not None:
            return (
                f"{label}: runtime/usage/IO error (rc={res.returncode}, marker={marker!r}): "
                f"{res.stderr.strip()}",
                True,
            )
        return (
            f"{label}: failed (rc={res.returncode}): {res.stderr.strip()}",
            False,
        )
    return None, False


def validate_semantic_error(
    res: CmdResult,
    *,
    label: str,
    is_cuesmith: bool,
    expected_exit_code: int | None,
    expected_error_paths: list[str],
    expected_json_paths: list[list[str]],
    expected_json: Any,
    has_expected_json: bool,
    expected_error_substrings: list[str],
    require_vet_json: bool = False,
    known_sources: Iterable[str] | None = None,
) -> tuple[str | None, bool]:
    """Validate an expected-error CmdResult; returns (error_msg, is_runtime_fault)."""
    crash = check_not_crashed(res, label)
    if crash:
        return crash, True

    utf8_err = check_output_utf8(res, label)
    if utf8_err:
        return utf8_err, True

    if expected_exit_code == 2:
        if res.returncode != 2:
            return (
                f"{label}: expected usage/IO exit code 2, got {res.returncode} "
                f"(stderr={res.stderr.strip()!r}, stdout={res.stdout.strip()!r})",
                False,
            )
    else:
        if res.returncode == 2:
            return (
                f"{label}: anti-false-green failure: returned exit 2 (usage/IO error) "
                f"when semantic error was expected (stderr={res.stderr.strip()!r})",
                True,
            )
        if res.returncode == 0:
            return (
                f"{label}: expected error, but exited 0 "
                f"(stdout={res.stdout.strip()!r})",
                False,
            )
        expected_rc = expected_exit_code if expected_exit_code is not None else 1
        if res.returncode != expected_rc:
            return (
                f"{label}: expected semantic error exit code {expected_rc}, got {res.returncode} "
                f"(stderr={res.stderr.strip()!r}, stdout={res.stdout.strip()!r})",
                True,
            )
        marker = looks_like_usage_or_io_error(res.stderr)
        if marker is not None:
            return (
                f"{label}: anti-false-green failure: stderr matched usage/IO marker "
                f"{marker!r}: {res.stderr.strip()!r}",
                True,
            )

    is_vet_json = require_vet_json or (
        is_cuesmith and is_vet_json_command(res.cmd, includes_bin=True)
    )
    enforce_vet_json = is_vet_json and expected_exit_code != 2
    need_json = enforce_vet_json or bool(expected_json_paths) or has_expected_json

    parsed: Any = None
    if need_json:
        try:
            parsed = parse_json_strict(res.stdout)
        except Exception as exc:
            return (
                f"{label}: invalid JSON on stdout: {exc} (stdout={res.stdout!r})",
                True,
            )
        if enforce_vet_json or expected_json_paths:
            if not isinstance(parsed, dict) or parsed.get("ok") is not False:
                return (
                    f"{label}: expected vet --json ok=false, got {parsed!r}",
                    True if enforce_vet_json else False,
                )
            errs = parsed.get("errors")
            if not isinstance(errs, list) or not errs:
                return (
                    f"{label}: expected non-empty errors object list, got {parsed!r}",
                    True if enforce_vet_json else False,
                )
            for idx, item in enumerate(errs):
                item_err = _validate_vet_json_error_item(item, idx)
                if item_err is not None:
                    return (
                        f"{label}: malformed vet --json error entry: {item_err}",
                        True,
                    )
            if expected_json_paths:
                actual_paths = [e["path"] for e in errs]
                for exp_path in expected_json_paths:
                    if exp_path not in actual_paths:
                        return (
                            f"{label}: expected JSON error path {exp_path!r} "
                            f"not in {actual_paths!r}",
                            False,
                        )
        if has_expected_json and not json_equal_strict(parsed, expected_json):
            return (
                f"{label}: error JSON mismatch: "
                f"{explain_json_diff(parsed, expected_json)}",
                False,
            )

    if enforce_vet_json and isinstance(parsed, dict) and isinstance(parsed.get("errors"), list):
        for path_str in expected_error_paths:
            if not matches_structured_error_path(path_str, parsed["errors"]):
                actual_paths = [
                    e.get("path") for e in parsed["errors"] if isinstance(e, dict)
                ]
                return (
                    f"{label}: expected error path {path_str!r} not found in structured JSON error paths "
                    f"{actual_paths!r}",
                    False,
                )
    else:
        for path_str in expected_error_paths:
            if not matches_error_path(
                path_str, res.stderr, known_sources=known_sources, is_cuesmith=is_cuesmith
            ):
                extracted = extract_diagnostic_paths(
                    res.stderr, known_sources=known_sources, is_cuesmith=is_cuesmith
                )
                return (
                    f"{label}: expected error path {path_str!r} not found in diagnostic path prefixes "
                    f"{extracted!r} (stderr={res.stderr.strip()!r})",
                    False,
                )

    combined = res.stderr + "\n" + res.stdout
    for sub in expected_error_substrings:
        if sub.lower() not in combined.lower():
            return (
                f"{label}: expected error substring {sub!r} not found in output "
                f"(stderr={res.stderr.strip()!r})",
                False,
            )

    return None, False


def safe_rel_path(base_dir: Path, rel: str) -> tuple[Path, str]:
    """Validate and resolve a relative file path strictly inside base_dir.

    Rejects empty strings, NUL bytes, absolute paths, Windows drive letters,
    and '..' parent traversals. Returns (resolved_path, normalized_posix_rel).
    """
    if not isinstance(rel, str) or not rel:
        raise ValueError(f"unsafe relative file path in test vector: {rel!r}")
    if "\x00" in rel:
        raise ValueError(f"NUL byte in test vector path: {rel!r}")
    if rel.startswith(("/", "\\")):
        raise ValueError(f"absolute path not allowed in test vector: {rel!r}")
    if re.match(r"^[A-Za-z]:", rel):
        raise ValueError(f"drive-letter path not allowed in test vector: {rel!r}")
    win_p = PureWindowsPath(rel)
    posix_p = PurePosixPath(rel)
    if win_p.is_absolute() or posix_p.is_absolute() or win_p.drive:
        raise ValueError(f"absolute/drive path not allowed in test vector: {rel!r}")
    raw_parts = re.split(r"[/\\]+", rel)
    if any(part == ".." for part in raw_parts):
        raise ValueError(f"parent traversal ('..') not allowed in test vector: {rel!r}")

    resolved_base = base_dir.resolve()
    rel_clean = Path(*[p for p in raw_parts if p and p != "."])
    if not rel_clean.parts:
        raise ValueError(f"path resolves to base directory itself: {rel!r}")
    target = (resolved_base / rel_clean).resolve()
    try:
        rel_out = target.relative_to(resolved_base)
    except ValueError as exc:
        raise ValueError(f"path escapes temp dir: {rel!r}") from exc
    if not rel_out.parts:
        raise ValueError(f"path resolves to base directory itself: {rel!r}")
    return target, rel_out.as_posix()


_PKG_IDENT_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def safe_input_arg_path(base_dir: Path, arg: str) -> tuple[Path, str]:
    """Validate and resolve a CLI input argument (file, directory, or dir:pkg) inside base_dir.

    Unlike safe_rel_path (used for writing files), this allows '.' / './' and optional
    ':pkg' qualifiers for package targets while still rejecting empty strings, NUL bytes,
    absolute paths, Windows drive letters, '..' traversal, paths escaping base_dir, and
    empty or invalid ':pkg' identifiers.
    """
    if not isinstance(arg, str) or not arg:
        raise ValueError(f"unsafe input argument in test vector: {arg!r}")
    if "\x00" in arg:
        raise ValueError(f"NUL byte in input argument: {arg!r}")
    if arg.startswith(("/", "\\")):
        raise ValueError(f"absolute path not allowed in input argument: {arg!r}")
    if re.match(r"^[A-Za-z]:", arg):
        raise ValueError(f"drive-letter path not allowed in input argument: {arg!r}")

    if ":" in arg:
        path_part, pkg_part = arg.split(":", 1)
        if not path_part:
            raise ValueError(
                f"empty directory path before ':pkg' in input argument: {arg!r}"
            )
        if not pkg_part or not _PKG_IDENT_RE.fullmatch(pkg_part):
            raise ValueError(f"invalid ':pkg' identifier in input argument: {arg!r}")
    else:
        path_part = arg

    if path_part.startswith(("/", "\\")):
        raise ValueError(f"absolute path not allowed in input argument: {arg!r}")
    if re.match(r"^[A-Za-z]:", path_part):
        raise ValueError(f"drive-letter path not allowed in input argument: {arg!r}")
    win_p = PureWindowsPath(path_part)
    posix_p = PurePosixPath(path_part)
    if win_p.is_absolute() or posix_p.is_absolute() or win_p.drive:
        raise ValueError(f"absolute/drive path not allowed in input argument: {arg!r}")
    raw_parts = re.split(r"[/\\]+", path_part)
    if any(part == ".." for part in raw_parts):
        raise ValueError(
            f"parent traversal ('..') not allowed in input argument: {arg!r}"
        )

    clean_parts = [p for p in raw_parts if p and p != "."]
    resolved_base = base_dir.resolve()
    target = (
        (resolved_base / Path(*clean_parts)).resolve()
        if clean_parts
        else resolved_base
    )
    try:
        rel_out = target.relative_to(resolved_base)
    except ValueError as exc:
        raise ValueError(f"input argument path escapes temp dir: {arg!r}") from exc
    return target, rel_out.as_posix()


def validate_input_args(base_dir: Path, inputs: list[str]) -> None:
    """Validate every non-stdin input_order argument through safe_input_arg_path."""
    for arg in inputs:
        if not isinstance(arg, str) or not arg:
            raise ValueError(f"invalid input_order entry: {arg!r}")
        if "\x00" in arg:
            raise ValueError(f"NUL byte in input_order entry: {arg!r}")
        if arg == "-":
            continue
        stripped = arg
        for pref in FORMAT_PREFIXES:
            if arg.startswith(pref):
                stripped = arg[len(pref):]
                break
        if stripped == "-":
            continue
        safe_input_arg_path(base_dir, stripped)


FMT_ZERO_ARG_FLAGS = frozenset({"--check", "-w", "--write"})
TRIM_ZERO_ARG_FLAGS = frozenset({"--write", "-w", "--check", "--diff"})
EXPORT_OUT_FORMATS = frozenset({"json", "yaml", "cue"})


def _validate_zero_arg_cli_flags(
    args: list[str], *, cmd_name: str, allowed_flags: frozenset[str]
) -> None:
    """Validate cuesmith_args/cue_args allowing ONLY known zero-arg options."""
    if not isinstance(args, list):
        raise ValueError(f"{cmd_name} args must be a list, got {type(args).__name__}")
    for tok in args:
        if not isinstance(tok, str) or not tok:
            raise ValueError(f"invalid {cmd_name} arg: {tok!r}")
        if "\x00" in tok:
            raise ValueError(f"NUL byte in {cmd_name} arg: {tok!r}")
        if tok == "--":
            raise ValueError(
                f"{cmd_name} flag separator '--' is not allowed in cuesmith_args/cue_args; "
                "specify target files via 'input_order' / 'files'"
            )
        if len(tok) > 1 and tok.startswith("-"):
            if "=" in tok:
                flag, _val = tok.split("=", 1)
                raise ValueError(
                    f"{cmd_name} flag {flag!r} does not accept an inline value: {tok!r}"
                )
            if tok not in allowed_flags:
                raise ValueError(
                    f"disallowed or unknown {cmd_name} flag in vector: {tok!r}"
                )
            continue
        raise ValueError(
            f"positional argument {tok!r} is not allowed in {cmd_name} cuesmith_args/cue_args; "
            f"specify target files via 'input_order' / 'files'"
        )


def validate_fmt_args(args: list[str]) -> None:
    """Validate fmt cuesmith_args/cue_args: allow ONLY known zero-arg fmt options.

    Positional file arguments and '--' are rejected here; all target files must
    come strictly from 'input_order' / 'files' so formatting and verification
    always operate on the exact same validated file list.
    """
    _validate_zero_arg_cli_flags(
        args, cmd_name="fmt", allowed_flags=FMT_ZERO_ARG_FLAGS
    )


def validate_trim_args(args: list[str]) -> None:
    """Validate trim cuesmith_args/cue_args: allow ONLY known zero-arg trim options.

    Positional file arguments and '--' are rejected here; all target files must
    come strictly from 'input_order' / 'files' so trimming and verification
    always operate on the exact same validated file/package list.
    """
    _validate_zero_arg_cli_flags(
        args, cmd_name="trim", allowed_flags=TRIM_ZERO_ARG_FLAGS
    )


def validate_export_args(args: list[str]) -> None:
    """Validate export_args against a strict option allowlist with exact arity.

    Rejects '--', unknown flags, missing/invalid option values, and ALL positional
    file arguments so export commands only ever read the validated overlay file list.
    """
    if not isinstance(args, list):
        raise ValueError(f"export_args must be a list, got {type(args).__name__}")
    i = 0
    n = len(args)
    while i < n:
        tok = args[i]
        if not isinstance(tok, str) or not tok:
            raise ValueError(f"invalid export_args entry: {tok!r}")
        if "\x00" in tok:
            raise ValueError(f"NUL byte in export_args entry: {tok!r}")
        if tok == "--":
            raise ValueError("flag separator '--' is not allowed in export_args")
        if not (len(tok) > 1 and tok.startswith("-")):
            raise ValueError(
                f"positional argument not allowed in export_args: {tok!r}"
            )
        if "=" in tok:
            flag, inline_val = tok.split("=", 1)
        else:
            flag, inline_val = tok, None

        if flag == "--concrete":
            if inline_val is not None:
                raise ValueError(
                    f"export flag {flag!r} does not accept an inline value: {tok!r}"
                )
            i += 1
            continue

        if flag in ("-e", "--expression", "--out", "--indent"):
            if inline_val is not None:
                val = inline_val
                next_i = i + 1
            else:
                if i + 1 >= n:
                    raise ValueError(f"missing value for export flag {flag!r}")
                val = args[i + 1]
                if not isinstance(val, str) or not val or "\x00" in val:
                    raise ValueError(f"invalid value for export flag {flag!r}: {val!r}")
                if val == "--":
                    raise ValueError(
                        f"missing value for export flag {flag!r} before '--'"
                    )
                next_i = i + 2

            if flag in ("-e", "--expression"):
                if not val:
                    raise ValueError(f"empty value for export flag {flag!r}")
            elif flag == "--out":
                if val != "json":
                    raise ValueError(
                        f"invalid --out value in export_args: {val!r} "
                        f"(fmt semantic verification requires JSON output; only 'json' is allowed)"
                    )
            elif flag == "--indent":
                if not (val.isascii() and val.isdigit() and int(val) <= 2147483647):
                    raise ValueError(
                        f"invalid --indent value in export_args: {val!r} "
                        f"(expected non-negative integer)"
                    )
            i = next_i
            continue

        raise ValueError(f"disallowed or unknown export flag in export_args: {flag!r}")


def write_case_files(base_dir: Path, files: dict[str, str]) -> dict[str, str]:
    """Write files strictly inside base_dir, returning normalized_key -> original_rel."""
    written: dict[str, str] = {}
    written_lower: dict[str, str] = {}
    for rel, content in files.items():
        target, norm = safe_rel_path(base_dir, rel)
        low = norm.lower()
        if low in written_lower:
            raise ValueError(
                f"duplicate/colliding file path in test vector: {rel!r} vs {written_lower[low]!r}"
            )
        written[norm] = rel
        written_lower[low] = rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content.encode("utf-8"))
    return written


@dataclass(frozen=True)
class CueComment:
    text: str
    line: int
    inline: bool
    owner_anchor: str | None
    offset: int = 0


def _scan_cue_structure(
    text: str,
) -> tuple[list[CueComment], list[tuple[str, str]], list[tuple[int, int, str | None]]]:
    """CUE-string-aware scanner returning (comments, ordered_events, code_tokens).

    code_tokens records (start_offset, end_offset, token_text) for every real
    non-comment, non-string-literal-value code token (quoted field labels ARE
    recorded as tokens; string/bytes literal values emit (start, end, None)
    sentinels so multi-token matches never bridge across string literals).
    """
    n = len(text)
    i = 0
    line = 1
    line_has_code = False
    line_anchor: str | None = None
    last_anchor: str | None = None
    at_stmt_start = True
    comments: list[CueComment] = []
    events: list[tuple[str, str]] = []
    code_tokens: list[tuple[int, int, str | None]] = []
    brace_depth = 0
    # Container stack entries: {"kind": "struct"|"list"|"pattern"|"paren", ...}
    containers: list[dict[str, Any]] = []

    def skip_interpolated_parens(pos: int, cur_line: int) -> tuple[int, int]:
        depth = 1
        while pos < n and depth > 0:
            ch = text[pos]
            if ch == "\n":
                cur_line += 1
                pos += 1
            elif ch == "/" and pos + 1 < n and text[pos + 1] == "/":
                end = text.find("\n", pos)
                pos = n if end == -1 else end
            elif ch == "#":
                j = pos
                while j < n and text[j] == "#":
                    j += 1
                if j < n and text[j] in ('"', "'"):
                    pos, cur_line = skip_quoted(j, cur_line, j - pos)
                else:
                    pos += 1
            elif ch in ('"', "'"):
                pos, cur_line = skip_quoted(pos, cur_line, 0)
            elif ch == "(":
                depth += 1
                pos += 1
            elif ch == ")":
                depth -= 1
                pos += 1
            else:
                pos += 1
        return pos, cur_line

    def skip_quoted(pos: int, cur_line: int, hashes: int) -> tuple[int, int]:
        quote = text[pos]
        if text[pos : pos + 3] == quote * 3:
            delim = quote * 3
            pos += 3
        else:
            delim = quote
            pos += 1
        esc_prefix = "\\" + ("#" * hashes)
        close_seq = delim + ("#" * hashes)
        while pos < n:
            if text.startswith(close_seq, pos):
                return pos + len(close_seq), cur_line
            if text.startswith(esc_prefix, pos):
                after_esc = pos + len(esc_prefix)
                if after_esc < n and text[after_esc] == "(":
                    pos, cur_line = skip_interpolated_parens(after_esc + 1, cur_line)
                    continue
                if after_esc < n:
                    if text[after_esc] == "\n":
                        cur_line += 1
                    pos = after_esc + 1
                    continue
            if text[pos] == "\n":
                cur_line += 1
            pos += 1
        return pos, cur_line

    def peek_ws(pos: int) -> int:
        while pos < n and text[pos] in (" ", "\t", "\r"):
            pos += 1
        return pos

    def is_pattern_bracket(pos: int) -> bool:
        """Look ahead from '[' (respecting strings, raw strings, and comments) to determine
        whether this '[...]' is a pattern constraint label '[...]:' rather than a list/index."""
        depth = 1
        p = pos + 1
        p_line = line
        while p < n and depth > 0:
            c2 = text[p]
            if c2 == "\n":
                p_line += 1
                p += 1
            elif c2 == "/" and p + 1 < n and text[p + 1] == "/":
                end = text.find("\n", p)
                p = n if end == -1 else end
            elif c2 == "#":
                j = p
                while j < n and text[j] == "#":
                    j += 1
                if j < n and text[j] in ('"', "'"):
                    p, p_line = skip_quoted(j, p_line, j - p)
                else:
                    p += 1
            elif c2 in ('"', "'"):
                p, p_line = skip_quoted(p, p_line, 0)
            elif c2 == "[":
                depth += 1
                p += 1
            elif c2 == "]":
                depth -= 1
                p += 1
            else:
                p += 1
        if depth != 0:
            return False
        k = peek_ws(p)
        if k < n and text[k] in ("?", "!"):
            k = peek_ws(k + 1)
        return k < n and text[k] == ":"

    def top_container() -> dict[str, Any] | None:
        return containers[-1] if containers else None

    def ensure_list_elem_started() -> None:
        nonlocal line_anchor, last_anchor
        frame = top_container()
        if frame is not None and frame["kind"] == "list" and not frame["in_elem"]:
            anc = f"list_elem:{frame['depth']}:{frame['elem_idx']}"
            events.append(("anchor", anc))
            line_anchor = anc
            last_anchor = anc
            frame["in_elem"] = True

    def set_list_can_end(can_end: bool) -> None:
        frame = top_container()
        if frame is not None and frame["kind"] == "list":
            frame["can_end_elem"] = can_end

    def in_struct_or_top() -> bool:
        frame = top_container()
        return frame is None or frame["kind"] == "struct"

    while i < n:
        ch = text[i]
        if ch == "\n":
            line += 1
            line_has_code = False
            line_anchor = None
            frame = top_container()
            if frame is not None and frame["kind"] == "list":
                if (
                    frame["in_elem"]
                    and frame["can_end_elem"]
                    and not frame["in_for_header"]
                ):
                    frame["elem_idx"] += 1
                    frame["in_elem"] = False
                    frame["can_end_elem"] = False
                at_stmt_start = False
            elif frame is not None and frame["kind"] in ("pattern", "paren"):
                at_stmt_start = False
            else:
                at_stmt_start = True
            i += 1
            continue
        if ch in (" ", "\t", "\r"):
            i += 1
            continue

        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            end = text.find("\n", i)
            if end == -1:
                end = n
            raw_c = text[i:end].rstrip("\r")
            is_inline = line_has_code
            owner = line_anchor if is_inline else last_anchor
            comments.append(
                CueComment(
                    text=raw_c,
                    line=line,
                    inline=is_inline,
                    owner_anchor=owner,
                    offset=i,
                )
            )
            tag = "comment_inline" if is_inline else "comment_standalone"
            events.append((tag, raw_c))
            i = end
            continue

        if ch == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            if j < n and text[j] in ('"', "'"):
                ensure_list_elem_started()
                hashes = j - i
                start_pos = i
                i, line = skip_quoted(j, line, hashes)
                is_field_label = False
                if in_struct_or_top():
                    k = peek_ws(i)
                    if k < n and text[k] in ("?", "!"):
                        k = peek_ws(k + 1)
                    if k < n and text[k] == ":":
                        is_field_label = True
                        if at_stmt_start:
                            lbl = f"field:{brace_depth}:{text[start_pos:i]}"
                            events.append(("anchor", lbl))
                            line_anchor = lbl
                            last_anchor = lbl
                code_tokens.append(
                    (start_pos, i, text[start_pos:i] if is_field_label else None)
                )
                set_list_can_end(True)
                line_has_code = True
                at_stmt_start = False
                continue

        if ch in ('"', "'"):
            ensure_list_elem_started()
            start_pos = i
            i, line = skip_quoted(i, line, 0)
            is_field_label = False
            if in_struct_or_top():
                k = peek_ws(i)
                if k < n and text[k] in ("?", "!"):
                    k = peek_ws(k + 1)
                if k < n and text[k] == ":":
                    is_field_label = True
                    if at_stmt_start:
                        lbl = f"field:{brace_depth}:{text[start_pos:i]}"
                        events.append(("anchor", lbl))
                        line_anchor = lbl
                        last_anchor = lbl
            code_tokens.append(
                (start_pos, i, text[start_pos:i] if is_field_label else None)
            )
            set_list_can_end(True)
            line_has_code = True
            at_stmt_start = False
            continue

        if ch == "{":
            ensure_list_elem_started()
            code_tokens.append((i, i + 1, "{"))
            brace_depth += 1
            containers.append({"kind": "struct", "depth": brace_depth})
            line_has_code = True
            at_stmt_start = True
            i += 1
            continue
        if ch == "}":
            code_tokens.append((i, i + 1, "}"))
            if containers and containers[-1]["kind"] == "struct":
                containers.pop()
            brace_depth = max(0, brace_depth - 1)
            anc = f"close_brace:{brace_depth}"
            events.append(("anchor", anc))
            line_anchor = anc
            last_anchor = anc
            set_list_can_end(True)
            line_has_code = True
            at_stmt_start = False
            i += 1
            continue
        if ch == "[":
            if is_pattern_bracket(i):
                code_tokens.append((i, i + 1, "["))
                anc = f"pattern:{brace_depth}"
                events.append(("anchor", anc))
                line_anchor = anc
                last_anchor = anc
                brace_depth += 1
                containers.append({"kind": "pattern", "depth": brace_depth})
                line_has_code = True
                at_stmt_start = False
                i += 1
                continue
            ensure_list_elem_started()
            code_tokens.append((i, i + 1, "["))
            brace_depth += 1
            containers.append(
                {
                    "kind": "list",
                    "depth": brace_depth,
                    "elem_idx": 0,
                    "in_elem": False,
                    "can_end_elem": False,
                    "in_for_header": False,
                }
            )
            line_has_code = True
            at_stmt_start = False
            i += 1
            continue
        if ch == "]":
            code_tokens.append((i, i + 1, "]"))
            popped_kind = containers[-1]["kind"] if containers else None
            if popped_kind in ("pattern", "list"):
                containers.pop()
            brace_depth = max(0, brace_depth - 1)
            if popped_kind == "pattern":
                anc = f"pattern_close:{brace_depth}"
            else:
                anc = f"close_bracket:{brace_depth}"
            events.append(("anchor", anc))
            line_anchor = anc
            last_anchor = anc
            set_list_can_end(True)
            line_has_code = True
            at_stmt_start = False
            i += 1
            continue
        if ch == "(":
            ensure_list_elem_started()
            code_tokens.append((i, i + 1, "("))
            containers.append({"kind": "paren", "depth": brace_depth})
            line_has_code = True
            at_stmt_start = False
            i += 1
            continue
        if ch == ")":
            code_tokens.append((i, i + 1, ")"))
            if containers and containers[-1]["kind"] == "paren":
                containers.pop()
            set_list_can_end(True)
            line_has_code = True
            at_stmt_start = False
            i += 1
            continue
        if ch == ",":
            code_tokens.append((i, i + 1, ","))
            frame = top_container()
            if frame is not None and frame["kind"] == "list":
                if not frame["in_for_header"] and frame["in_elem"]:
                    frame["elem_idx"] += 1
                    frame["in_elem"] = False
                    frame["can_end_elem"] = False
                at_stmt_start = False
            elif in_struct_or_top():
                at_stmt_start = True
            line_has_code = True
            i += 1
            continue
        if ch == ";":
            code_tokens.append((i, i + 1, ";"))
            line_has_code = True
            if in_struct_or_top():
                at_stmt_start = True
            i += 1
            continue

        if text.startswith("...", i):
            ensure_list_elem_started()
            code_tokens.append((i, i + 3, "..."))
            set_list_can_end(True)
            line_has_code = True
            at_stmt_start = False
            i += 3
            continue

        if ch.isdigit():
            ensure_list_elem_started()
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] in (".", "_")):
                if text[j] in ("e", "E") and j + 1 < n and text[j + 1] in ("+", "-"):
                    j += 2
                    continue
                j += 1
            code_tokens.append((i, j, text[i:j]))
            set_list_can_end(True)
            line_has_code = True
            at_stmt_start = False
            i = j
            continue

        if ch.isalpha() or ch in ("_", "#", "$"):
            ensure_list_elem_started()
            j = i + 1
            while j < n and (text[j].isalnum() or text[j] in ("_", "#", "$")):
                j += 1
            word = text[i:j]
            code_tokens.append((i, j, word))
            frame = top_container()
            if frame is not None and frame["kind"] == "list":
                if word == "for":
                    frame["in_for_header"] = True
                    frame["can_end_elem"] = False
                elif word == "in":
                    frame["in_for_header"] = False
                    frame["can_end_elem"] = False
                elif word in ("if", "let"):
                    frame["can_end_elem"] = False
                else:
                    frame["can_end_elem"] = True
            elif at_stmt_start and in_struct_or_top():
                if word in ("package", "import", "let"):
                    anc = f"decl:{brace_depth}:{word}"
                    events.append(("anchor", anc))
                    line_anchor = anc
                    last_anchor = anc
                else:
                    k = peek_ws(j)
                    if k < n and text[k] in ("?", "!"):
                        k = peek_ws(k + 1)
                    if k < n and text[k] == ":":
                        anc = f"field:{brace_depth}:{word}"
                        events.append(("anchor", anc))
                        line_anchor = anc
                        last_anchor = anc
            line_has_code = True
            at_stmt_start = False
            i = j
            continue

        ensure_list_elem_started()
        code_tokens.append((i, i + 1, ch))
        set_list_can_end(False)
        line_has_code = True
        at_stmt_start = False
        i += 1

    return comments, events, code_tokens


def _scan_cue_comments_and_anchors(
    text: str,
) -> tuple[list[CueComment], list[tuple[str, str]]]:
    """CUE-string-aware scanner returning (comments, ordered_events)."""
    comments, events, _ = _scan_cue_structure(text)
    return comments, events


def _tokenize_cue_target(target_text: str) -> list[str]:
    """Tokenize an expected_comment_before target snippet into CUE code tokens."""
    n = len(target_text)
    i = 0
    toks: list[str] = []
    while i < n:
        ch = target_text[i]
        if ch.isspace():
            i += 1
            continue
        if ch == "#":
            j = i
            while j < n and target_text[j] == "#":
                j += 1
            if j < n and target_text[j] in ('"', "'"):
                hashes = j - i
                quote = target_text[j]
                if target_text[j : j + 3] == quote * 3:
                    delim = quote * 3
                    p = j + 3
                else:
                    delim = quote
                    p = j + 1
                esc_prefix = "\\" + ("#" * hashes)
                close_seq = delim + ("#" * hashes)
                while p < n:
                    if target_text.startswith(close_seq, p):
                        p += len(close_seq)
                        break
                    if target_text.startswith(esc_prefix, p):
                        p += len(esc_prefix) + 1
                        continue
                    p += 1
                toks.append(target_text[i:p])
                i = p
                continue
        if ch in ('"', "'"):
            quote = ch
            if target_text[i : i + 3] == quote * 3:
                delim = quote * 3
                p = i + 3
            else:
                delim = quote
                p = i + 1
            while p < n:
                if target_text.startswith(delim, p):
                    p += len(delim)
                    break
                if target_text[p] == "\\" and p + 1 < n:
                    p += 2
                    continue
                p += 1
            toks.append(target_text[i:p])
            i = p
            continue
        if target_text.startswith("...", i):
            toks.append("...")
            i += 3
            continue
        if ch.isdigit():
            j = i + 1
            while j < n and (target_text[j].isalnum() or target_text[j] in (".", "_")):
                if (
                    target_text[j] in ("e", "E")
                    and j + 1 < n
                    and target_text[j + 1] in ("+", "-")
                ):
                    j += 2
                    continue
                j += 1
            toks.append(target_text[i:j])
            i = j
            continue
        if ch.isalpha() or ch in ("_", "#", "$"):
            j = i + 1
            while j < n and (target_text[j].isalnum() or target_text[j] in ("_", "#", "$")):
                j += 1
            toks.append(target_text[i:j])
            i = j
            continue
        toks.append(ch)
        i += 1
    return toks


def _find_real_code_target_offsets(
    code_tokens: list[tuple[int, int, str | None]], target_text: str
) -> list[int]:
    """Return start offsets of all real non-string code occurrences of target_text."""
    want = _tokenize_cue_target(target_text)
    if not want:
        return []
    m = len(want)
    offsets: list[int] = []
    for idx in range(len(code_tokens) - m + 1):
        matched = True
        for k in range(m):
            if code_tokens[idx + k][2] != want[k]:
                matched = False
                break
        if matched:
            offsets.append(code_tokens[idx][0])
    return offsets


def extract_cue_comments(text: str) -> list[CueComment]:
    comments, _ = _scan_cue_comments_and_anchors(text)
    return comments


def verify_fmt_comments(
    orig_files: dict[str, str],
    formatted_files: dict[str, str],
    expected_comments: list[str],
    expected_comment_before: list[Any] | None = None,
) -> str | None:
    """Verify per-file exact comment count, order, and field-ownership preservation."""
    all_fmt_comment_texts: list[str] = []
    fmt_scans: dict[str, tuple[list[CueComment], list[tuple[int, int, str | None]]]] = {}

    for rel, orig_text in orig_files.items():
        if rel not in formatted_files:
            return f"formatted output missing file {rel!r}"
        fmt_text = formatted_files[rel]
        orig_comments, orig_events, _ = _scan_cue_structure(orig_text)
        fmt_comments, fmt_events, fmt_tokens = _scan_cue_structure(fmt_text)
        fmt_scans[rel] = (fmt_comments, fmt_tokens)

        orig_texts = [c.text for c in orig_comments]
        fmt_texts = [c.text for c in fmt_comments]
        if orig_texts != fmt_texts:
            return (
                f"comment count/order mismatch in {rel!r}: "
                f"before={orig_texts!r}, after={fmt_texts!r}"
            )

        if orig_events != fmt_events:
            return (
                f"comment field-ownership drift detected in {rel!r}:\n"
                f"  before events={orig_events!r}\n"
                f"  after  events={fmt_events!r}"
            )
        all_fmt_comment_texts.extend(fmt_texts)

    remaining = list(all_fmt_comment_texts)
    for exp in expected_comments:
        if exp not in remaining:
            return (
                f"expected real comment {exp!r} not preserved in extracted comments "
                f"{all_fmt_comment_texts!r}"
            )
        remaining.remove(exp)

    if expected_comment_before:
        for rule in expected_comment_before:
            if isinstance(rule, dict):
                c_txt = rule.get("comment")
                before_tok = rule.get("before")
                target_file = rule.get("file")
            elif isinstance(rule, (list, tuple)) and len(rule) in (2, 3):
                c_txt = rule[0]
                before_tok = rule[1]
                target_file = rule[2] if len(rule) == 3 else None
            else:
                return f"invalid expected_comment_before rule: {rule!r}"

            if not isinstance(c_txt, str) or not isinstance(before_tok, str):
                return f"invalid expected_comment_before rule: {rule!r}"
            if target_file is not None and not isinstance(target_file, str):
                return f"invalid expected_comment_before target file: {rule!r}"

            candidates = (
                [target_file] if target_file is not None else list(formatted_files.keys())
            )
            matched = False
            for rel in candidates:
                if rel not in formatted_files:
                    continue
                if rel in fmt_scans:
                    rel_comments, rel_tokens = fmt_scans[rel]
                else:
                    rel_comments, _, rel_tokens = _scan_cue_structure(formatted_files[rel])
                c_offsets = [c.offset for c in rel_comments if c.text == c_txt]
                t_offsets = _find_real_code_target_offsets(rel_tokens, before_tok)
                if c_offsets and t_offsets and min(c_offsets) < min(t_offsets):
                    matched = True
                    break
            if not matched:
                return (
                    f"expected_comment_before failed: real comment {c_txt!r} not before "
                    f"real code {before_tok!r}"
                )

    return None


def get_out_format(args: list[str]) -> str | None:
    for i, tok in enumerate(args):
        if tok == "--out" and i + 1 < len(args):
            return args[i + 1]
        if tok.startswith("--out="):
            return tok.split("=", 1)[1]
    return None


def resolve_cuesmith_binary(explicit: Path | None) -> Path:
    if explicit is not None:
        resolved = explicit.resolve()
        if not resolved.is_file():
            raise SystemExit(f"--cuesmith-bin not found: {resolved}")
        return resolved

    build_script = repo_root() / "scripts" / "build_cli.py"
    if not build_script.is_file():
        raise SystemExit(f"cannot locate build script: {build_script}")
    proc = subprocess.run(
        [sys.executable, str(build_script), "--json"],
        cwd=str(repo_root()),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        if proc.stdout:
            sys.stderr.write(proc.stdout)
        if proc.stderr:
            sys.stderr.write(proc.stderr)
        raise SystemExit(f"scripts/build_cli.py failed with exit {proc.returncode}")
    meta = json.loads(proc.stdout)
    binary = Path(meta["binary"]).resolve()
    if not binary.is_file():
        raise SystemExit(f"built cuesmith binary missing: {binary}")
    return binary


def resolve_cue_binary(explicit: str | None) -> str | None:
    if explicit is not None:
        p = Path(explicit)
        if p.is_file():
            return str(p.resolve())
        found = shutil.which(explicit)
        return found
    return shutil.which("cue")


def _parse_optional_exit_code(val: Any, vid: str) -> int | None:
    if val is None:
        return None
    if isinstance(val, bool):
        raise SystemExit(f"{vid}: invalid expected_exit_code {val!r}")
    if isinstance(val, Decimal):
        if not val.is_finite() or val != int(val):
            raise SystemExit(f"{vid}: non-integer expected_exit_code {val!r}")
        return int(val)
    if isinstance(val, int):
        return val
    raise SystemExit(f"{vid}: invalid expected_exit_code {val!r}")


def load_vectors(suite_dir: Path) -> list[dict[str, Any]]:
    if not suite_dir.is_dir():
        raise SystemExit(f"suite directory does not exist: {suite_dir}")
    json_files = sorted(suite_dir.glob("*.json"))
    if not json_files:
        raise SystemExit(f"no *.json vector files found in {suite_dir}")

    vectors: list[dict[str, Any]] = []
    seen_ids: set[str] = set()
    for path in json_files:
        raw = parse_json_strict(path.read_text(encoding="utf-8"))
        if isinstance(raw, list):
            entries = raw
        elif isinstance(raw, dict) and isinstance(raw.get("cases"), list):
            entries = raw["cases"]
        else:
            raise SystemExit(
                f"{path.name}: expected JSON array or object with 'cases' list"
            )
        for idx, item in enumerate(entries):
            if not isinstance(item, dict):
                raise SystemExit(f"{path.name}[{idx}]: vector must be an object")
            vid = item.get("id")
            if not isinstance(vid, str) or not vid.strip():
                raise SystemExit(f"{path.name}[{idx}]: missing non-empty 'id'")
            if vid in seen_ids:
                raise SystemExit(f"duplicate vector id {vid!r} in {path.name}")
            seen_ids.add(vid)

            scope = item.get("scope")
            if scope not in ("common", "cuesmith_ext", "known_diff"):
                raise SystemExit(f"{vid}: invalid scope {scope!r}")
            kind = item.get("kind")
            if kind not in ("export", "vet", "fmt", "trim"):
                raise SystemExit(f"{vid}: invalid kind {kind!r}")
            expect = item.get("expect")
            if expect not in ("ok", "error"):
                raise SystemExit(f"{vid}: invalid expect {expect!r}")
            files = item.get("files")
            if not isinstance(files, dict):
                raise SystemExit(f"{vid}: 'files' must be an object")

            exp_exit = _parse_optional_exit_code(item.get("expected_exit_code"), vid)
            if exp_exit == 2 and scope != "cuesmith_ext":
                raise SystemExit(
                    f"{vid}: expected_exit_code=2 (usage/IO error) is only allowed under scope 'cuesmith_ext'"
                )
            mc_args = list(item.get("cuesmith_args") or [])
            raw_inputs = list(item.get("input_order") or [])
            if (
                kind == "fmt"
                and _args_have_flag([*mc_args, *raw_inputs], "--check")
                and scope != "cuesmith_ext"
            ):
                raise SystemExit(
                    f"{vid}: 'fmt --check' cannot run under scope {scope!r}; must use 'cuesmith_ext'"
                )
            if (
                kind == "trim"
                and (
                    _args_have_flag([*mc_args, *raw_inputs], "--check")
                    or _args_have_flag([*mc_args, *raw_inputs], "--diff")
                )
                and scope != "cuesmith_ext"
            ):
                raise SystemExit(
                    f"{vid}: 'trim --check/--diff' cannot run under scope {scope!r}; must use 'cuesmith_ext'"
                )

            has_cue_err_paths = "cue_expected_error_paths" in item
            has_cue_err_subs = "cue_expected_error_substrings" in item
            if has_cue_err_paths or has_cue_err_subs:
                if scope == "cuesmith_ext":
                    raise SystemExit(
                        f"{vid}: cue_expected_error_* overrides are forbidden under scope 'cuesmith_ext'"
                    )
                if expect != "error" or kind not in ("export", "vet"):
                    raise SystemExit(
                        f"{vid}: cue_expected_error_* overrides are only allowed on expect='error' export/vet vectors"
                    )
            if has_cue_err_paths:
                cue_paths = item["cue_expected_error_paths"]
                if not isinstance(cue_paths, list) or not all(
                    isinstance(p, str) and bool(p) for p in cue_paths
                ):
                    raise SystemExit(
                        f"{vid}: 'cue_expected_error_paths' must be a list of non-empty strings"
                    )
                if len(cue_paths) == 0 and list(item.get("expected_error_paths") or []):
                    cue_subs_check = item.get("cue_expected_error_substrings")
                    if not isinstance(cue_subs_check, list) or not cue_subs_check:
                        raise SystemExit(
                            f"{vid}: empty 'cue_expected_error_paths' with non-empty 'expected_error_paths' requires non-empty 'cue_expected_error_substrings'"
                        )
            if has_cue_err_subs:
                cue_subs = item["cue_expected_error_substrings"]
                if not isinstance(cue_subs, list) or not all(
                    isinstance(s, str) and bool(s.strip()) for s in cue_subs
                ):
                    raise SystemExit(
                        f"{vid}: 'cue_expected_error_substrings' must be a list of non-empty strings"
                    )

            item = dict(item)
            if "expected_exit_code" in item:
                item["expected_exit_code"] = exp_exit
            item["_source_file"] = path.name
            vectors.append(item)
    return vectors


def run_export_case(
    vec: dict[str, Any],
    *,
    cuesmith_bin: Path,
    cue_bin: str | None,
    run_oracle: bool,
    timeout: float,
) -> VectorOutcome:
    expect = vec["expect"]
    files: dict[str, str] = vec["files"]
    inputs: list[str] = list(vec.get("input_order", list(files.keys())))
    stdin_text: str | None = vec.get("stdin")

    raw_mc_args = vec.get("cuesmith_args")
    raw_cue_args = vec.get("cue_args")
    if raw_mc_args is None:
        mc_args = ["--out", "json"]
    else:
        mc_args = list(raw_mc_args)
    if raw_cue_args is None:
        cue_args = list(mc_args)
    else:
        cue_args = list(raw_cue_args)

    out_fmt = get_out_format(mc_args) or "json"
    has_exp_json = "expected_json" in vec
    exp_json = vec.get("expected_json")
    exp_err_paths: list[str] = list(vec.get("expected_error_paths", []))
    cue_err_paths: list[str] = (
        list(vec["cue_expected_error_paths"])
        if "cue_expected_error_paths" in vec
        else exp_err_paths
    )
    exp_json_paths: list[list[str]] = list(vec.get("expected_json_paths", []))
    exp_err_subs: list[str] = list(vec.get("expected_error_substrings", []))
    cue_err_subs: list[str] = list(vec.get("cue_expected_error_substrings", []))
    exp_subs: list[str] = list(vec.get("expected_substrings", []))
    exp_exit: int | None = vec.get("expected_exit_code")

    with tempfile.TemporaryDirectory(prefix="mc_oracle_exp_") as td:
        tmp = Path(td)
        write_case_files(tmp, files)
        validate_input_args(tmp, inputs)

        mc_res = run_tool(
            [str(cuesmith_bin), "export", *mc_args, *inputs],
            cwd=tmp,
            timeout=timeout,
            stdin_text=stdin_text,
        )

        if expect == "ok":
            mc_err, mc_fault = classify_ok_failure(mc_res, "cuesmith export")
            if mc_err:
                return VectorOutcome(False, mc_err, runtime_fault=mc_fault)

            mc_parsed: Any = None
            if out_fmt == "json":
                try:
                    mc_parsed = parse_json_strict(mc_res.stdout)
                except Exception as exc:
                    return VectorOutcome(
                        False,
                        f"cuesmith export produced invalid JSON: {exc}\nstdout={mc_res.stdout!r}",
                        runtime_fault=True,
                    )
                if has_exp_json and not json_equal_strict(mc_parsed, exp_json):
                    return VectorOutcome(
                        False,
                        f"cuesmith export JSON != expected_json: "
                        f"{explain_json_diff(mc_parsed, exp_json)}",
                    )
            else:
                for sub in exp_subs:
                    if sub not in mc_res.stdout:
                        return VectorOutcome(
                            False,
                            f"cuesmith export ({out_fmt}) missing substring {sub!r} "
                            f"in stdout={mc_res.stdout!r}",
                        )
                if out_fmt == "yaml" and has_exp_json:
                    with tempfile.TemporaryDirectory(prefix="cuesmith_yaml_rt_") as rt_td:
                        rt_dir = Path(rt_td)
                        roundtrip = rt_dir / "roundtrip.yaml"
                        roundtrip.write_bytes(mc_res.stdout.encode("utf-8"))
                        rt_res = run_tool(
                            [str(cuesmith_bin), "export", "--out", "json", roundtrip.name],
                            cwd=rt_dir,
                            timeout=timeout,
                        )
                    rt_err, rt_fault = classify_ok_failure(
                        rt_res, "cuesmith YAML roundtrip"
                    )
                    if rt_err:
                        return VectorOutcome(False, rt_err, runtime_fault=rt_fault)
                    try:
                        mc_parsed = parse_json_strict(rt_res.stdout)
                    except Exception as exc:
                        return VectorOutcome(
                            False,
                            f"cuesmith YAML roundtrip invalid JSON: {exc}",
                            runtime_fault=True,
                        )
                    if not json_equal_strict(mc_parsed, exp_json):
                        return VectorOutcome(
                            False,
                            f"cuesmith YAML roundtrip JSON != expected_json: "
                            f"{explain_json_diff(mc_parsed, exp_json)}",
                        )

            if run_oracle and cue_bin is not None:
                cue_res = run_tool(
                    [cue_bin, "export", *cue_args, *inputs],
                    cwd=tmp,
                    timeout=timeout,
                    stdin_text=stdin_text,
                )
                cue_err, cue_fault = classify_ok_failure(cue_res, "official cue export")
                if cue_err:
                    return VectorOutcome(
                        False,
                        cue_err,
                        semantic_diff=not cue_fault,
                        runtime_fault=cue_fault,
                        did_official_compare=True,
                    )
                if out_fmt == "json":
                    try:
                        cue_parsed = parse_json_strict(cue_res.stdout)
                    except Exception as exc:
                        return VectorOutcome(
                            False,
                            f"official cue produced invalid JSON: {exc}",
                            semantic_diff=False,
                            runtime_fault=True,
                            did_official_compare=True,
                        )
                    if not json_equal_strict(mc_parsed, cue_parsed):
                        return VectorOutcome(
                            False,
                            f"oracle mismatch (cuesmith vs cue): "
                            f"{explain_json_diff(mc_parsed, cue_parsed)}",
                            semantic_diff=True,
                            runtime_fault=False,
                            did_official_compare=True,
                        )
                elif out_fmt == "yaml":
                    with tempfile.TemporaryDirectory(prefix="cuesmith_oracle_cmp_") as cmp_td:
                        cmp_dir = Path(cmp_td)
                        mc_y = cmp_dir / "mc.yaml"
                        cue_y = cmp_dir / "cue.yaml"
                        mc_y.write_bytes(mc_res.stdout.encode("utf-8"))
                        cue_y.write_bytes(cue_res.stdout.encode("utf-8"))
                        r1 = run_tool(
                            [cue_bin, "export", "--out", "json", mc_y.name],
                            cwd=cmp_dir,
                            timeout=timeout,
                        )
                        r2 = run_tool(
                            [cue_bin, "export", "--out", "json", cue_y.name],
                            cwd=cmp_dir,
                            timeout=timeout,
                        )
                    r1_err, r1_fault = classify_ok_failure(
                        r1, "official cue YAML->JSON (cuesmith output)"
                    )
                    r2_err, r2_fault = classify_ok_failure(
                        r2, "official cue YAML->JSON (cue output)"
                    )
                    if r1_err or r2_err:
                        is_fault = r1_fault or r2_fault or (r2_err is not None)
                        return VectorOutcome(
                            False,
                            f"oracle YAML->JSON conversion failed: {r1_err or r2_err}",
                            semantic_diff=not is_fault,
                            runtime_fault=is_fault,
                            did_official_compare=True,
                        )
                    try:
                        j1 = parse_json_strict(r1.stdout)
                        j2 = parse_json_strict(r2.stdout)
                    except Exception as exc:
                        return VectorOutcome(
                            False,
                            f"oracle YAML->JSON produced invalid JSON: {exc}",
                            semantic_diff=False,
                            runtime_fault=True,
                            did_official_compare=True,
                        )
                    if not json_equal_strict(j1, j2):
                        return VectorOutcome(
                            False,
                            f"oracle YAML semantic mismatch: {explain_json_diff(j1, j2)}",
                            semantic_diff=True,
                            runtime_fault=False,
                            did_official_compare=True,
                        )
                elif out_fmt == "cue":
                    with tempfile.TemporaryDirectory(prefix="cuesmith_oracle_cmp_") as cmp_td:
                        cmp_dir = Path(cmp_td)
                        mc_c = cmp_dir / "mc.cue"
                        cue_c = cmp_dir / "cue.cue"
                        mc_c.write_bytes(mc_res.stdout.encode("utf-8"))
                        cue_c.write_bytes(cue_res.stdout.encode("utf-8"))
                        r1 = run_tool(
                            [cue_bin, "export", "--out", "json", mc_c.name],
                            cwd=cmp_dir,
                            timeout=timeout,
                        )
                        r2 = run_tool(
                            [cue_bin, "export", "--out", "json", cue_c.name],
                            cwd=cmp_dir,
                            timeout=timeout,
                        )
                    r1_err, r1_fault = classify_ok_failure(
                        r1, "official cue CUE->JSON (cuesmith output)"
                    )
                    r2_err, r2_fault = classify_ok_failure(
                        r2, "official cue CUE->JSON (cue output)"
                    )
                    if r1_err or r2_err:
                        is_fault = r1_fault or r2_fault or (r2_err is not None)
                        return VectorOutcome(
                            False,
                            f"oracle CUE->JSON conversion failed: {r1_err or r2_err}",
                            semantic_diff=not is_fault,
                            runtime_fault=is_fault,
                            did_official_compare=True,
                        )
                    try:
                        j1 = parse_json_strict(r1.stdout)
                        j2 = parse_json_strict(r2.stdout)
                    except Exception as exc:
                        return VectorOutcome(
                            False,
                            f"oracle CUE->JSON produced invalid JSON: {exc}",
                            semantic_diff=False,
                            runtime_fault=True,
                            did_official_compare=True,
                        )
                    if not json_equal_strict(j1, j2):
                        return VectorOutcome(
                            False,
                            f"oracle CUE semantic mismatch: {explain_json_diff(j1, j2)}",
                            semantic_diff=True,
                            runtime_fault=False,
                            did_official_compare=True,
                        )
                else:
                    return VectorOutcome(
                        False,
                        f"unsupported export output format for oracle comparison: {out_fmt!r}",
                        runtime_fault=True,
                        did_official_compare=False,
                    )
                return VectorOutcome(True, "", did_official_compare=True)
            return VectorOutcome(True, "", did_official_compare=False)

        # expect == "error"
        known_sources = build_known_sources(files.keys(), inputs)
        err, is_fault = validate_semantic_error(
            mc_res,
            label="cuesmith export",
            is_cuesmith=True,
            expected_exit_code=exp_exit,
            expected_error_paths=exp_err_paths,
            expected_json_paths=exp_json_paths,
            expected_json=exp_json,
            has_expected_json=has_exp_json,
            expected_error_substrings=exp_err_subs,
            known_sources=known_sources,
        )
        if err:
            return VectorOutcome(False, err, runtime_fault=is_fault)

        if run_oracle and cue_bin is not None:
            cue_res = run_tool(
                [cue_bin, "export", *cue_args, *inputs],
                cwd=tmp,
                timeout=timeout,
                stdin_text=stdin_text,
            )
            cue_err, cue_fault = validate_semantic_error(
                cue_res,
                label="cue export",
                is_cuesmith=False,
                expected_exit_code=None,
                expected_error_paths=cue_err_paths,
                expected_json_paths=[],
                expected_json=None,
                has_expected_json=False,
                expected_error_substrings=cue_err_subs,
                known_sources=known_sources,
            )
            if cue_err:
                return VectorOutcome(
                    False,
                    cue_err,
                    semantic_diff=not cue_fault,
                    runtime_fault=cue_fault,
                    did_official_compare=True,
                )
            return VectorOutcome(True, "", did_official_compare=True)
        return VectorOutcome(True, "", did_official_compare=False)


def run_vet_case(
    vec: dict[str, Any],
    *,
    cuesmith_bin: Path,
    cue_bin: str | None,
    run_oracle: bool,
    timeout: float,
) -> VectorOutcome:
    expect = vec["expect"]
    files: dict[str, str] = vec["files"]
    inputs: list[str] = list(vec.get("input_order", list(files.keys())))
    stdin_text: str | None = vec.get("stdin")

    mc_args = list(vec.get("cuesmith_args") or [])
    cue_args = list(
        vec["cue_args"] if vec.get("cue_args") is not None else mc_args
    )
    mc_cmd = [str(cuesmith_bin), "vet", *mc_args, *inputs]
    vet_json = is_vet_json_command(mc_cmd, includes_bin=True)
    known_sources = build_known_sources(files.keys(), inputs)

    has_exp_json = "expected_json" in vec
    exp_json = vec.get("expected_json")
    exp_err_paths: list[str] = list(vec.get("expected_error_paths", []))
    cue_err_paths: list[str] = (
        list(vec["cue_expected_error_paths"])
        if "cue_expected_error_paths" in vec
        else exp_err_paths
    )
    exp_json_paths: list[list[str]] = list(vec.get("expected_json_paths", []))
    exp_err_subs: list[str] = list(vec.get("expected_error_substrings", []))
    cue_err_subs: list[str] = list(vec.get("cue_expected_error_substrings", []))
    exp_exit: int | None = vec.get("expected_exit_code")

    with tempfile.TemporaryDirectory(prefix="mc_oracle_vet_") as td:
        tmp = Path(td)
        write_case_files(tmp, files)
        validate_input_args(tmp, inputs)

        mc_res = run_tool(
            mc_cmd,
            cwd=tmp,
            timeout=timeout,
            stdin_text=stdin_text,
        )

        if expect == "ok":
            mc_err, mc_fault = classify_ok_failure(mc_res, "cuesmith vet")
            if mc_err:
                return VectorOutcome(False, mc_err, runtime_fault=mc_fault)
            if vet_json or has_exp_json:
                try:
                    mc_parsed = parse_json_strict(mc_res.stdout)
                except Exception as exc:
                    return VectorOutcome(
                        False,
                        f"cuesmith vet produced invalid JSON: {exc} (stdout={mc_res.stdout!r})",
                        runtime_fault=True,
                    )
                if vet_json:
                    if (
                        not isinstance(mc_parsed, dict)
                        or mc_parsed.get("ok") is not True
                        or not isinstance(mc_parsed.get("errors"), list)
                        or len(mc_parsed["errors"]) != 0
                    ):
                        return VectorOutcome(
                            False,
                            f"cuesmith vet --json ok contract violated: expected ok=true and empty errors, got {mc_parsed!r}",
                            runtime_fault=True,
                        )
                if has_exp_json and not json_equal_strict(mc_parsed, exp_json):
                    return VectorOutcome(
                        False,
                        f"cuesmith vet JSON mismatch: {explain_json_diff(mc_parsed, exp_json)}",
                    )

            if run_oracle and cue_bin is not None:
                cue_res = run_tool(
                    [cue_bin, "vet", *cue_args, *inputs],
                    cwd=tmp,
                    timeout=timeout,
                    stdin_text=stdin_text,
                )
                cue_err, cue_fault = classify_ok_failure(cue_res, "official cue vet")
                if cue_err:
                    return VectorOutcome(
                        False,
                        cue_err,
                        semantic_diff=not cue_fault,
                        runtime_fault=cue_fault,
                        did_official_compare=True,
                    )
                return VectorOutcome(True, "", did_official_compare=True)
            return VectorOutcome(True, "", did_official_compare=False)

        # expect == "error"
        err, is_fault = validate_semantic_error(
            mc_res,
            label="cuesmith vet",
            is_cuesmith=True,
            expected_exit_code=exp_exit,
            expected_error_paths=exp_err_paths,
            expected_json_paths=exp_json_paths,
            expected_json=exp_json,
            has_expected_json=has_exp_json,
            expected_error_substrings=exp_err_subs,
            require_vet_json=vet_json,
            known_sources=known_sources,
        )
        if err:
            return VectorOutcome(False, err, runtime_fault=is_fault)

        if run_oracle and cue_bin is not None:
            cue_res = run_tool(
                [cue_bin, "vet", *cue_args, *inputs],
                cwd=tmp,
                timeout=timeout,
                stdin_text=stdin_text,
            )
            cue_err, cue_fault = validate_semantic_error(
                cue_res,
                label="cue vet",
                is_cuesmith=False,
                expected_exit_code=None,
                expected_error_paths=cue_err_paths,
                expected_json_paths=[],
                expected_json=None,
                has_expected_json=False,
                expected_error_substrings=cue_err_subs,
                known_sources=known_sources,
            )
            if cue_err:
                return VectorOutcome(
                    False,
                    cue_err,
                    semantic_diff=not cue_fault,
                    runtime_fault=cue_fault,
                    did_official_compare=True,
                )
            return VectorOutcome(True, "", did_official_compare=True)
        return VectorOutcome(True, "", did_official_compare=False)


def stage_overlay_files(
    *,
    schema_dir: Path,
    dest_dir: Path,
    schema_files: list[str],
    sample_files: dict[str, str],
) -> list[str]:
    """Copy schema_files and write sample_files strictly inside dest_dir with collision rejection."""
    schema_norms: dict[str, str] = {}
    for rel in schema_files:
        if not isinstance(rel, str) or rel.startswith("-"):
            raise ValueError(
                f"flag-like schema file path is not allowed in overlay: {rel!r}"
            )
        src, norm = safe_rel_path(schema_dir, rel)
        if norm.startswith("-"):
            raise ValueError(
                f"flag-like normalized schema file path is not allowed in overlay: {rel!r}"
            )
        dst, _ = safe_rel_path(dest_dir, rel)
        low = norm.lower()
        if low in schema_norms:
            raise ValueError(
                f"duplicate/colliding schema file path: {rel!r} vs {schema_norms[low]!r}"
            )
        schema_norms[low] = rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(src.read_bytes())

    sample_norms: dict[str, str] = {}
    for rel, content in sample_files.items():
        if not isinstance(rel, str) or rel.startswith("-"):
            raise ValueError(
                f"flag-like sample file path is not allowed in overlay: {rel!r}"
            )
        dst, norm = safe_rel_path(dest_dir, rel)
        if norm.startswith("-"):
            raise ValueError(
                f"flag-like normalized sample file path is not allowed in overlay: {rel!r}"
            )
        low = norm.lower()
        if low in schema_norms:
            raise ValueError(
                f"sample file {rel!r} collides with schema file {schema_norms[low]!r}"
            )
        if low in sample_norms:
            raise ValueError(
                f"duplicate/colliding sample file path: {rel!r} vs {sample_norms[low]!r}"
            )
        sample_norms[low] = rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(content.encode("utf-8"))

    return list(schema_files) + list(sample_files.keys())


def _eval_sample_overlay(
    *,
    schema_dir: Path,
    schema_files: list[str],
    sample_files: dict[str, str],
    export_args: list[str],
    cuesmith_bin: Path,
    cue_bin: str | None,
    run_oracle: bool,
    timeout: float,
    expect_ok: bool,
    expected_error_paths: list[str],
    stage_label: str,
) -> tuple[VectorOutcome, Any]:
    """Copy schema files + sample overlay into a fresh temp dir and export."""
    validate_export_args(export_args)
    with tempfile.TemporaryDirectory(prefix="mc_fmt_sem_") as td:
        tmp = Path(td)
        all_inputs = stage_overlay_files(
            schema_dir=schema_dir,
            dest_dir=tmp,
            schema_files=schema_files,
            sample_files=sample_files,
        )
        overlay_sources = build_known_sources(all_inputs, all_inputs)

        mc_res = run_tool(
            [str(cuesmith_bin), "export", "--out", "json", *export_args, *all_inputs],
            cwd=tmp,
            timeout=timeout,
        )
        if expect_ok:
            mc_err, mc_fault = classify_ok_failure(mc_res, f"cuesmith ({stage_label})")
            if mc_err:
                return VectorOutcome(False, mc_err, runtime_fault=mc_fault), None
            try:
                mc_json = parse_json_strict(mc_res.stdout)
            except Exception as exc:
                return (
                    VectorOutcome(
                        False,
                        f"cuesmith ({stage_label}) invalid JSON: {exc}",
                        runtime_fault=True,
                    ),
                    None,
                )

            if run_oracle and cue_bin is not None:
                cue_res = run_tool(
                    [cue_bin, "export", "--out", "json", *export_args, *all_inputs],
                    cwd=tmp,
                    timeout=timeout,
                )
                cue_err, cue_fault = classify_ok_failure(cue_res, f"cue ({stage_label})")
                if cue_err:
                    return (
                        VectorOutcome(
                            False,
                            cue_err,
                            semantic_diff=not cue_fault,
                            runtime_fault=cue_fault,
                            did_official_compare=True,
                        ),
                        mc_json,
                    )
                try:
                    cue_json = parse_json_strict(cue_res.stdout)
                except Exception as exc:
                    return (
                        VectorOutcome(
                            False,
                            f"cue ({stage_label}) invalid JSON: {exc}",
                            semantic_diff=False,
                            runtime_fault=True,
                            did_official_compare=True,
                        ),
                        mc_json,
                    )
                if not json_equal_strict(mc_json, cue_json):
                    return (
                        VectorOutcome(
                            False,
                            f"oracle mismatch ({stage_label}): "
                            f"{explain_json_diff(mc_json, cue_json)}",
                            semantic_diff=True,
                            runtime_fault=False,
                            did_official_compare=True,
                        ),
                        mc_json,
                    )
                return VectorOutcome(True, "", did_official_compare=True), mc_json
            return VectorOutcome(True, "", did_official_compare=False), mc_json

        # expect_ok == False (invalid_sample must fail with semantic error)
        err, is_fault = validate_semantic_error(
            mc_res,
            label=f"cuesmith ({stage_label})",
            is_cuesmith=True,
            expected_exit_code=None,
            expected_error_paths=expected_error_paths,
            expected_json_paths=[],
            expected_json=None,
            has_expected_json=False,
            expected_error_substrings=[],
            known_sources=overlay_sources,
        )
        if err:
            return VectorOutcome(False, err, runtime_fault=is_fault), None

        if run_oracle and cue_bin is not None:
            cue_res = run_tool(
                [cue_bin, "export", "--out", "json", *export_args, *all_inputs],
                cwd=tmp,
                timeout=timeout,
            )
            cue_err, cue_fault = validate_semantic_error(
                cue_res,
                label=f"cue ({stage_label})",
                is_cuesmith=False,
                expected_exit_code=None,
                expected_error_paths=expected_error_paths,
                expected_json_paths=[],
                expected_json=None,
                has_expected_json=False,
                expected_error_substrings=[],
                known_sources=overlay_sources,
            )
            if cue_err:
                return (
                    VectorOutcome(
                        False,
                        cue_err,
                        semantic_diff=not cue_fault,
                        runtime_fault=cue_fault,
                        did_official_compare=True,
                    ),
                    None,
                )
            return VectorOutcome(True, "", did_official_compare=True), None
        return VectorOutcome(True, "", did_official_compare=False), None


def run_fmt_case(
    vec: dict[str, Any],
    *,
    cuesmith_bin: Path,
    cue_bin: str | None,
    run_oracle: bool,
    timeout: float,
) -> VectorOutcome:
    scope = vec["scope"]
    expect = vec["expect"]
    files: dict[str, str] = vec["files"]
    inputs: list[str] = list(vec.get("input_order", list(files.keys())))
    stdin_text: str | None = vec.get("stdin")
    mc_args: list[str] = list(vec.get("cuesmith_args") or [])
    cue_args: list[str] = list(vec.get("cue_args") or [])
    has_check_flag = _args_have_flag([*mc_args, *inputs], "--check")
    exp_comments: list[str] = list(vec.get("expected_comments", []))
    exp_comment_before: list[Any] = list(
        vec.get("expected_comment_before", [])
    )
    exp_err_paths: list[str] = list(vec.get("expected_error_paths", []))
    exp_err_subs: list[str] = list(vec.get("expected_error_substrings", []))
    exp_exit: int | None = vec.get("expected_exit_code")
    concrete: bool = bool(vec.get("concrete", True))
    has_exp_json = "expected_json" in vec
    exp_json = vec.get("expected_json")
    export_args: list[str] = list(vec.get("export_args") or [])

    if has_check_flag and scope != "cuesmith_ext":
        return VectorOutcome(
            False,
            f"fmt --check cannot run under scope {scope!r}; must use 'cuesmith_ext'",
            runtime_fault=True,
            did_official_compare=False,
        )

    with tempfile.TemporaryDirectory(prefix="mc_oracle_fmt_") as td:
        tmp = Path(td)
        written_files = write_case_files(tmp, files)
        validate_input_args(tmp, inputs)
        validate_fmt_args(mc_args)
        if cue_args:
            validate_fmt_args(cue_args)
        validate_export_args(export_args)
        known_sources = build_known_sources(files.keys(), inputs)

        # Special mode: fmt --check or expected error (never counted as official comparison)
        if has_check_flag or expect == "error":
            mc_res = run_tool(
                [str(cuesmith_bin), "fmt", *mc_args, *inputs],
                cwd=tmp,
                timeout=timeout,
                stdin_text=stdin_text,
            )
            if expect == "ok":
                mc_err, mc_fault = classify_ok_failure(mc_res, "cuesmith fmt")
                if mc_err:
                    return VectorOutcome(
                        False, mc_err, runtime_fault=mc_fault, did_official_compare=False
                    )
                return VectorOutcome(True, "", did_official_compare=False)
            err, is_fault = validate_semantic_error(
                mc_res,
                label="cuesmith fmt",
                is_cuesmith=True,
                expected_exit_code=exp_exit,
                expected_error_paths=exp_err_paths,
                expected_json_paths=[],
                expected_json=None,
                has_expected_json=False,
                expected_error_substrings=exp_err_subs,
                known_sources=known_sources,
            )
            if err:
                return VectorOutcome(
                    False, err, runtime_fault=is_fault, did_official_compare=False
                )
            return VectorOutcome(True, "", did_official_compare=False)

        # Standard comment-preserving + idempotence + semantic invariance fmt test
        if any(f == "-" or f == "cue:-" for f in inputs):
            raise ValueError(
                "standard fmt vector cannot mix stdin ('-') into input_order"
            )
        schema_files = list(inputs)
        if not schema_files:
            raise ValueError("standard fmt vector must specify at least one file")
        orig_texts: dict[str, str] = {}
        for rel in schema_files:
            if rel.startswith("-"):
                raise ValueError(
                    f"flag-like entry {rel!r} is not allowed in fmt input_order"
                )
            target, norm = safe_rel_path(tmp, rel)
            if norm not in written_files:
                raise ValueError(
                    f"fmt input {rel!r} is not in the vector's validated files set"
                )
            orig_texts[rel] = target.read_bytes().decode("utf-8", errors="strict")

        did_compare = False
        oracle_diffs: list[str] = []

        def _handle_overlay_outcome(out: VectorOutcome) -> VectorOutcome | None:
            nonlocal did_compare
            did_compare = did_compare or out.did_official_compare
            if out.passed:
                return None
            if scope == "known_diff" and out.semantic_diff and not out.runtime_fault:
                # Never short-circuit fmt/comment/idempotence/local semantic checks on known_diff;
                # record the clean official oracle diff and verify all local invariants first.
                oracle_diffs.append(out.detail)
                return None
            return VectorOutcome(
                False,
                out.detail,
                semantic_diff=out.semantic_diff,
                runtime_fault=out.runtime_fault,
                did_official_compare=did_compare,
            )

        before_json: Any = None
        if concrete:
            out_pre, before_json = _eval_sample_overlay(
                schema_dir=tmp,
                schema_files=schema_files,
                sample_files={},
                export_args=export_args,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
                expect_ok=True,
                expected_error_paths=[],
                stage_label="pre-fmt concrete",
            )
            fatal = _handle_overlay_outcome(out_pre)
            if fatal is not None:
                return fatal
        else:
            valid_sample = vec.get("valid_sample")
            invalid_sample = vec.get("invalid_sample")
            if not isinstance(valid_sample, dict) or not isinstance(invalid_sample, dict):
                return VectorOutcome(
                    False,
                    "non-concrete fmt vector must provide both 'valid_sample' and 'invalid_sample' dicts",
                    runtime_fault=True,
                )
            out_pre_v, before_json = _eval_sample_overlay(
                schema_dir=tmp,
                schema_files=schema_files,
                sample_files=valid_sample,
                export_args=export_args,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
                expect_ok=True,
                expected_error_paths=[],
                stage_label="pre-fmt valid_sample",
            )
            fatal = _handle_overlay_outcome(out_pre_v)
            if fatal is not None:
                return fatal
            out_pre_i, _ = _eval_sample_overlay(
                schema_dir=tmp,
                schema_files=schema_files,
                sample_files=invalid_sample,
                export_args=export_args,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
                expect_ok=False,
                expected_error_paths=exp_err_paths,
                stage_label="pre-fmt invalid_sample",
            )
            fatal = _handle_overlay_outcome(out_pre_i)
            if fatal is not None:
                return fatal

        # Pass 1: format in-place
        fmt1 = run_tool(
            [str(cuesmith_bin), "fmt", *mc_args, *schema_files],
            cwd=tmp,
            timeout=timeout,
        )
        fmt1_err, fmt1_fault = classify_ok_failure(fmt1, "cuesmith fmt pass 1")
        if fmt1_err:
            return VectorOutcome(
                False, fmt1_err, runtime_fault=fmt1_fault, did_official_compare=did_compare
            )

        pass1_bytes: dict[str, bytes] = {}
        formatted_texts: dict[str, str] = {}
        for rel in schema_files:
            target, _ = safe_rel_path(tmp, rel)
            raw = target.read_bytes()
            if b"\r\n" in raw:
                return VectorOutcome(
                    False,
                    f"formatted file {rel!r} contains CRLF",
                    did_official_compare=did_compare,
                )
            try:
                decoded = raw.decode("utf-8", errors="strict")
            except UnicodeDecodeError as exc:
                return VectorOutcome(
                    False,
                    f"formatted file {rel!r} contains invalid UTF-8: {exc}",
                    runtime_fault=True,
                    did_official_compare=did_compare,
                )
            pass1_bytes[rel] = raw
            formatted_texts[rel] = decoded

        # Verify per-file real comment count, order, and field ownership
        comment_err = verify_fmt_comments(
            orig_texts, formatted_texts, exp_comments, exp_comment_before
        )
        if comment_err:
            return VectorOutcome(
                False, comment_err, did_official_compare=did_compare
            )

        # Verify fmt --check exits 0
        chk = run_tool(
            [str(cuesmith_bin), "fmt", "--check", *schema_files],
            cwd=tmp,
            timeout=timeout,
        )
        chk_err, chk_fault = classify_ok_failure(chk, "cuesmith fmt --check")
        if chk_err:
            return VectorOutcome(
                False,
                f"cuesmith fmt --check failed after fmt: {chk_err}",
                runtime_fault=chk_fault,
                did_official_compare=did_compare,
            )

        # Pass 2: strict byte-for-byte idempotence
        fmt2 = run_tool(
            [str(cuesmith_bin), "fmt", *mc_args, *schema_files],
            cwd=tmp,
            timeout=timeout,
        )
        fmt2_err, fmt2_fault = classify_ok_failure(fmt2, "cuesmith fmt pass 2")
        if fmt2_err:
            return VectorOutcome(
                False, fmt2_err, runtime_fault=fmt2_fault, did_official_compare=did_compare
            )
        for rel in schema_files:
            target, _ = safe_rel_path(tmp, rel)
            raw2 = target.read_bytes()
            if raw2 != pass1_bytes[rel]:
                return VectorOutcome(
                    False,
                    f"fmt not idempotent on {rel!r}:\n"
                    f"pass1={pass1_bytes[rel]!r}\npass2={raw2!r}",
                    did_official_compare=did_compare,
                )

        # Semantic invariance AFTER fmt
        if concrete:
            out_post, after_json = _eval_sample_overlay(
                schema_dir=tmp,
                schema_files=schema_files,
                sample_files={},
                export_args=export_args,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
                expect_ok=True,
                expected_error_paths=[],
                stage_label="post-fmt concrete",
            )
            fatal = _handle_overlay_outcome(out_post)
            if fatal is not None:
                return fatal
            if not json_equal_strict(before_json, after_json):
                return VectorOutcome(
                    False,
                    f"fmt altered concrete semantics: "
                    f"{explain_json_diff(before_json, after_json)}",
                    did_official_compare=did_compare,
                )
            if has_exp_json and not json_equal_strict(after_json, exp_json):
                return VectorOutcome(
                    False,
                    f"post-fmt JSON != expected_json: "
                    f"{explain_json_diff(after_json, exp_json)}",
                    did_official_compare=did_compare,
                )
        else:
            valid_sample = vec["valid_sample"]
            invalid_sample = vec["invalid_sample"]
            out_post_v, after_json = _eval_sample_overlay(
                schema_dir=tmp,
                schema_files=schema_files,
                sample_files=valid_sample,
                export_args=export_args,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
                expect_ok=True,
                expected_error_paths=[],
                stage_label="post-fmt valid_sample",
            )
            fatal = _handle_overlay_outcome(out_post_v)
            if fatal is not None:
                return fatal
            if not json_equal_strict(before_json, after_json):
                return VectorOutcome(
                    False,
                    f"fmt altered valid_sample semantics: "
                    f"{explain_json_diff(before_json, after_json)}",
                    did_official_compare=did_compare,
                )
            if has_exp_json and not json_equal_strict(after_json, exp_json):
                return VectorOutcome(
                    False,
                    f"post-fmt valid_sample JSON != expected_json: "
                    f"{explain_json_diff(after_json, exp_json)}",
                    did_official_compare=did_compare,
                )
            out_post_i, _ = _eval_sample_overlay(
                schema_dir=tmp,
                schema_files=schema_files,
                sample_files=invalid_sample,
                export_args=export_args,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
                expect_ok=False,
                expected_error_paths=exp_err_paths,
                stage_label="post-fmt invalid_sample",
            )
            fatal = _handle_overlay_outcome(out_post_i)
            if fatal is not None:
                return fatal

        if oracle_diffs:
            return VectorOutcome(
                False,
                "; ".join(oracle_diffs),
                semantic_diff=True,
                runtime_fault=False,
                did_official_compare=did_compare,
            )

        return VectorOutcome(True, "", did_official_compare=did_compare)


def _read_utf8_case_file(
    base_dir: Path, rel: str, *, label: str
) -> tuple[str | None, str | None, bool]:
    """Read a validated relative file as strict UTF-8; returns (text, err, is_fault)."""
    target, _ = safe_rel_path(base_dir, rel)
    if not target.is_file():
        return None, f"{label}: expected file {rel!r} does not exist", False
    raw = target.read_bytes()
    try:
        return raw.decode("utf-8", errors="strict"), None, False
    except UnicodeDecodeError as exc:
        return None, f"{label}: file {rel!r} contains invalid UTF-8: {exc}", True


def _verify_dir_unchanged(
    base_dir: Path, snapshot: dict[str, bytes], *, label: str
) -> str | None:
    """Verify every file in snapshot is byte-identical and no extra files exist."""
    for norm, orig_bytes in snapshot.items():
        path = base_dir / norm
        if not path.is_file():
            return f"{label}: expected file {norm!r} to remain unchanged, but it was removed"
        cur_bytes = path.read_bytes()
        if cur_bytes != orig_bytes:
            return (
                f"{label}: expected file {norm!r} to remain unchanged, "
                f"but it was modified (before={orig_bytes!r}, after={cur_bytes!r})"
            )
    actual_rels = {
        p.relative_to(base_dir).as_posix()
        for p in base_dir.rglob("*")
        if p.is_file()
    }
    extra = sorted(actual_rels - set(snapshot.keys()))
    if extra:
        return f"{label}: unexpected extra files written on disk: {extra!r}"
    return None


def _run_export_json(
    cmd: list[str], *, cwd: Path, timeout: float, label: str
) -> tuple[Any, str | None, bool]:
    """Run an export --out json command and strictly parse its stdout."""
    res = run_tool(cmd, cwd=cwd, timeout=timeout)
    err, fault = classify_ok_failure(res, label)
    if err:
        return None, err, fault
    try:
        return parse_json_strict(res.stdout), None, False
    except Exception as exc:
        return None, f"{label} produced invalid JSON: {exc}\nstdout={res.stdout!r}", True


def _verify_trim_file_assertions(
    base_dir: Path,
    stdout: str,
    *,
    expected_stdout_substrings: list[str],
    expected_trimmed_files: dict[str, str],
    expected_file_substrings: dict[str, list[str]],
    forbidden_file_substrings: dict[str, list[str]],
) -> tuple[str | None, bool]:
    """Verify stdout and on-disk file content assertions after trim."""
    for sub in expected_stdout_substrings:
        if sub not in stdout:
            return (
                f"cuesmith trim: expected stdout substring {sub!r} not found "
                f"(stdout={stdout!r})",
                False,
            )

    for rel, exp_text in expected_trimmed_files.items():
        actual, err, fault = _read_utf8_case_file(
            base_dir, rel, label="cuesmith trim expected_trimmed_files"
        )
        if err is not None:
            return err, fault
        assert actual is not None
        if actual.replace("\r\n", "\n") != exp_text.replace("\r\n", "\n"):
            return (
                f"cuesmith trim: file {rel!r} content mismatch:\n"
                f"actual={actual!r}\nexpected={exp_text!r}",
                False,
            )

    for rel, subs in expected_file_substrings.items():
        actual, err, fault = _read_utf8_case_file(
            base_dir, rel, label="cuesmith trim expected_file_substrings"
        )
        if err is not None:
            return err, fault
        assert actual is not None
        for sub in subs:
            if sub not in actual:
                return (
                    f"cuesmith trim: file {rel!r} missing expected substring {sub!r} "
                    f"(content={actual!r})",
                    False,
                )

    for rel, subs in forbidden_file_substrings.items():
        actual, err, fault = _read_utf8_case_file(
            base_dir, rel, label="cuesmith trim forbidden_file_substrings"
        )
        if err is not None:
            return err, fault
        assert actual is not None
        for sub in subs:
            if sub in actual:
                return (
                    f"cuesmith trim: file {rel!r} contains forbidden substring {sub!r} "
                    f"(content={actual!r})",
                    False,
                )

    return None, False


def _validate_trim_dict_str(val: Any, field_name: str) -> dict[str, str]:
    if val is None:
        return {}
    if not isinstance(val, dict) or not all(
        isinstance(k, str) and isinstance(v, str) for k, v in val.items()
    ):
        raise ValueError(f"{field_name} must be a dict[str, str]")
    return dict(val)


def _validate_trim_dict_str_list(val: Any, field_name: str) -> dict[str, list[str]]:
    if val is None:
        return {}
    if not isinstance(val, dict):
        raise ValueError(f"{field_name} must be a dict[str, list[str]]")
    out: dict[str, list[str]] = {}
    for k, v in val.items():
        if not isinstance(k, str) or not isinstance(v, list) or not all(
            isinstance(s, str) for s in v
        ):
            raise ValueError(f"{field_name}[{k!r}] must be a list[str]")
        out[k] = list(v)
    return out


def _validate_trim_str_list(val: Any, field_name: str) -> list[str]:
    if val is None:
        return []
    if not isinstance(val, list) or not all(isinstance(s, str) for s in val):
        raise ValueError(f"{field_name} must be a list[str]")
    return list(val)


def run_trim_case(
    vec: dict[str, Any],
    *,
    cuesmith_bin: Path,
    cue_bin: str | None,
    run_oracle: bool,
    timeout: float,
) -> VectorOutcome:
    scope = vec["scope"]
    expect = vec["expect"]
    files: dict[str, str] = vec["files"]
    inputs: list[str] = list(vec.get("input_order", list(files.keys())))
    export_inputs: list[str] = list(vec.get("export_inputs", inputs))
    stdin_text: str | None = vec.get("stdin")

    raw_mc_args = vec.get("cuesmith_args")
    mc_args: list[str] = ["--write"] if raw_mc_args is None else list(raw_mc_args)
    raw_cue_args = vec.get("cue_args")
    cue_args: list[str] = [] if raw_cue_args is None else list(raw_cue_args)

    exp_exit: int | None = vec.get("expected_exit_code")
    exp_trimmed_files = _validate_trim_dict_str(
        vec.get("expected_trimmed_files"), "expected_trimmed_files"
    )
    exp_file_subs = _validate_trim_dict_str_list(
        vec.get("expected_file_substrings"), "expected_file_substrings"
    )
    forb_file_subs = _validate_trim_dict_str_list(
        vec.get("forbidden_file_substrings"), "forbidden_file_substrings"
    )
    exp_stdout_subs = _validate_trim_str_list(
        vec.get("expected_stdout_substrings"), "expected_stdout_substrings"
    )
    exp_err_subs = _validate_trim_str_list(
        vec.get("expected_error_substrings"), "expected_error_substrings"
    )
    exp_err_paths = _validate_trim_str_list(
        vec.get("expected_error_paths"), "expected_error_paths"
    )
    has_exp_json = "expected_json" in vec
    exp_json = vec.get("expected_json")

    has_check = _args_have_flag([*mc_args, *inputs], "--check")
    has_diff = _args_have_flag([*mc_args, *inputs], "--diff")
    mutates = _args_have_flag(mc_args, "--write") or _args_have_flag(mc_args, "-w")
    has_stdin_input = any(arg == "-" or arg == "cue:-" for arg in inputs)

    if (has_check or has_diff) and scope != "cuesmith_ext":
        return VectorOutcome(
            False,
            f"trim --check/--diff cannot run under scope {scope!r}; must use 'cuesmith_ext'",
            runtime_fault=True,
            did_official_compare=False,
        )

    verify_export_equiv = (
        bool(vec["verify_export_equiv"])
        if "verify_export_equiv" in vec
        else (
            expect == "ok"
            and mutates
            and not has_stdin_input
            and not has_check
            and not has_diff
        )
    )
    verify_idempotent = (
        bool(vec["verify_idempotent"])
        if "verify_idempotent" in vec
        else (expect == "ok" and mutates and not has_check and not has_diff)
    )
    verify_unchanged = (
        bool(vec["verify_unchanged"])
        if "verify_unchanged" in vec
        else (not mutates or expect == "error")
    )

    with tempfile.TemporaryDirectory(prefix="mc_oracle_trim_") as td:
        tmp = Path(td)
        written_files = write_case_files(tmp, files)
        for arg in [*inputs, *export_inputs]:
            if arg != "-" and arg.startswith("-"):
                raise ValueError(f"flag-like entry {arg!r} is not allowed in trim inputs")
        validate_input_args(tmp, inputs)
        validate_input_args(tmp, export_inputs)
        validate_trim_args(mc_args)
        if cue_args:
            validate_trim_args(cue_args)
        known_sources = build_known_sources(files.keys(), inputs)

        snapshot: dict[str, bytes] = {
            norm: (tmp / norm).read_bytes() for norm in written_files
        }

        orig_json: Any = None
        if (
            expect == "ok"
            and (verify_export_equiv or (has_exp_json and not mutates))
            and not has_stdin_input
            and not (exp_exit is not None and exp_exit != 0)
        ):
            orig_json, pre_err, pre_fault = _run_export_json(
                [str(cuesmith_bin), "export", "--out", "json", *export_inputs],
                cwd=tmp,
                timeout=timeout,
                label="cuesmith pre-trim export",
            )
            if pre_err:
                return VectorOutcome(False, pre_err, runtime_fault=pre_fault)

        mc_res = run_tool(
            [str(cuesmith_bin), "trim", *mc_args, *inputs],
            cwd=tmp,
            timeout=timeout,
            stdin_text=stdin_text,
        )

        if expect == "error":
            err, is_fault = validate_semantic_error(
                mc_res,
                label="cuesmith trim",
                is_cuesmith=True,
                expected_exit_code=exp_exit,
                expected_error_paths=exp_err_paths,
                expected_json_paths=[],
                expected_json=None,
                has_expected_json=False,
                expected_error_substrings=exp_err_subs,
                known_sources=known_sources,
            )
            if err:
                return VectorOutcome(
                    False, err, runtime_fault=is_fault, did_official_compare=False
                )
            for sub in exp_stdout_subs:
                if sub not in mc_res.stdout:
                    return VectorOutcome(
                        False,
                        f"cuesmith trim: expected stdout substring {sub!r} not found "
                        f"(stdout={mc_res.stdout!r})",
                        did_official_compare=False,
                    )
            if verify_unchanged:
                unch_err = _verify_dir_unchanged(
                    tmp, snapshot, label="cuesmith trim (error)"
                )
                if unch_err:
                    return VectorOutcome(
                        False, unch_err, did_official_compare=False
                    )
            return VectorOutcome(True, "", did_official_compare=False)

        # expect == "ok"
        if exp_exit is not None and exp_exit != 0:
            crash = check_not_crashed(mc_res, "cuesmith trim")
            if crash:
                return VectorOutcome(False, crash, runtime_fault=True)
            utf8_err = check_output_utf8(mc_res, "cuesmith trim")
            if utf8_err:
                return VectorOutcome(False, utf8_err, runtime_fault=True)
            marker = looks_like_usage_or_io_error(mc_res.stderr)
            if marker is not None and exp_exit != 2:
                return VectorOutcome(
                    False,
                    f"cuesmith trim: anti-false-green failure: stderr matched usage/IO marker "
                    f"{marker!r}: {mc_res.stderr.strip()!r}",
                    runtime_fault=True,
                )
            if mc_res.returncode != exp_exit:
                return VectorOutcome(
                    False,
                    f"cuesmith trim: expected exit code {exp_exit}, got {mc_res.returncode} "
                    f"(stderr={mc_res.stderr.strip()!r}, stdout={mc_res.stdout.strip()!r})",
                    runtime_fault=mc_res.returncode == 2,
                )
        else:
            mc_err, mc_fault = classify_ok_failure(mc_res, "cuesmith trim")
            if mc_err:
                return VectorOutcome(False, mc_err, runtime_fault=mc_fault)

        if verify_unchanged:
            unch_err = _verify_dir_unchanged(tmp, snapshot, label="cuesmith trim")
            if unch_err:
                return VectorOutcome(False, unch_err)

        assert_err, assert_fault = _verify_trim_file_assertions(
            tmp,
            mc_res.stdout,
            expected_stdout_substrings=exp_stdout_subs,
            expected_trimmed_files=exp_trimmed_files,
            expected_file_substrings=exp_file_subs,
            forbidden_file_substrings=forb_file_subs,
        )
        if assert_err:
            return VectorOutcome(False, assert_err, runtime_fault=assert_fault)

        trimmed_json: Any = None
        if mutates and not has_stdin_input:
            if verify_export_equiv or has_exp_json or (run_oracle and cue_bin is not None):
                trimmed_json, post_err, post_fault = _run_export_json(
                    [str(cuesmith_bin), "export", "--out", "json", *export_inputs],
                    cwd=tmp,
                    timeout=timeout,
                    label="cuesmith post-trim export",
                )
                if post_err:
                    return VectorOutcome(False, post_err, runtime_fault=post_fault)
                if verify_export_equiv and not json_equal_strict(orig_json, trimmed_json):
                    return VectorOutcome(
                        False,
                        f"cuesmith trim altered export semantics: "
                        f"{explain_json_diff(orig_json, trimmed_json)}",
                    )
                if has_exp_json and not json_equal_strict(trimmed_json, exp_json):
                    return VectorOutcome(
                        False,
                        f"post-trim export JSON != expected_json: "
                        f"{explain_json_diff(trimmed_json, exp_json)}",
                    )
        elif not mutates and has_exp_json and not has_stdin_input:
            if orig_json is None:
                orig_json, post_err, post_fault = _run_export_json(
                    [str(cuesmith_bin), "export", "--out", "json", *export_inputs],
                    cwd=tmp,
                    timeout=timeout,
                    label="cuesmith export",
                )
                if post_err:
                    return VectorOutcome(False, post_err, runtime_fault=post_fault)
            trimmed_json = orig_json
            if not json_equal_strict(trimmed_json, exp_json):
                return VectorOutcome(
                    False,
                    f"export JSON != expected_json: "
                    f"{explain_json_diff(trimmed_json, exp_json)}",
                )

        if mutates and verify_idempotent:
            pass1_snapshot: dict[str, bytes] = {
                norm: (tmp / norm).read_bytes()
                for norm in written_files
                if (tmp / norm).is_file()
            }
            chk_res = run_tool(
                [str(cuesmith_bin), "trim", "--check", *inputs],
                cwd=tmp,
                timeout=timeout,
            )
            chk_err, chk_fault = classify_ok_failure(
                chk_res, "cuesmith trim --check (idempotence)"
            )
            if chk_err:
                return VectorOutcome(
                    False,
                    f"cuesmith trim not idempotent (--check failed after --write): {chk_err}",
                    runtime_fault=chk_fault,
                )
            chk_unch_err = _verify_dir_unchanged(
                tmp, pass1_snapshot, label="cuesmith trim --check (idempotence)"
            )
            if chk_unch_err:
                return VectorOutcome(False, chk_unch_err)

        if run_oracle and cue_bin is not None and not has_check and not has_diff:
            with tempfile.TemporaryDirectory(prefix="mc_oracle_trim_cue_") as cue_td:
                tmp_cue = Path(cue_td)
                write_case_files(tmp_cue, files)
                cue_trim_res = run_tool(
                    [cue_bin, "trim", *cue_args, *inputs],
                    cwd=tmp_cue,
                    timeout=timeout,
                    stdin_text=stdin_text,
                )
                cue_err, cue_fault = classify_ok_failure(cue_trim_res, "official cue trim")
                if cue_err:
                    return VectorOutcome(
                        False,
                        cue_err,
                        semantic_diff=not cue_fault,
                        runtime_fault=cue_fault,
                        did_official_compare=True,
                    )
                if not has_stdin_input:
                    if trimmed_json is None:
                        trimmed_json, mc_exp_err, mc_exp_fault = _run_export_json(
                            [str(cuesmith_bin), "export", "--out", "json", *export_inputs],
                            cwd=tmp,
                            timeout=timeout,
                            label="cuesmith post-trim export",
                        )
                        if mc_exp_err:
                            return VectorOutcome(
                                False,
                                mc_exp_err,
                                runtime_fault=mc_exp_fault,
                                did_official_compare=True,
                            )
                    cue_json, cue_exp_err, cue_exp_fault = _run_export_json(
                        [cue_bin, "export", "--out", "json", *export_inputs],
                        cwd=tmp_cue,
                        timeout=timeout,
                        label="official cue post-trim export",
                    )
                    if cue_exp_err:
                        return VectorOutcome(
                            False,
                            cue_exp_err,
                            semantic_diff=not cue_exp_fault,
                            runtime_fault=cue_exp_fault,
                            did_official_compare=True,
                        )
                    if not json_equal_strict(trimmed_json, cue_json):
                        return VectorOutcome(
                            False,
                            f"oracle mismatch (cuesmith vs cue after trim): "
                            f"{explain_json_diff(trimmed_json, cue_json)}",
                            semantic_diff=True,
                            runtime_fault=False,
                            did_official_compare=True,
                        )
            return VectorOutcome(True, "", did_official_compare=True)

        return VectorOutcome(True, "", did_official_compare=False)


def apply_known_diff_policy(scope: str, outcome: VectorOutcome) -> VectorOutcome:
    """Only downgrade clean semantic diffs under scope=='known_diff'; never mask runtime faults."""
    if (
        scope == "known_diff"
        and not outcome.passed
        and outcome.semantic_diff
        and not outcome.runtime_fault
    ):
        return VectorOutcome(
            passed=True,
            detail=f"known_diff tracked: {outcome.detail}",
            semantic_diff=True,
            runtime_fault=False,
            did_official_compare=outcome.did_official_compare,
        )
    return outcome


def run_vector(
    vec: dict[str, Any],
    *,
    mode: str,
    cuesmith_bin: Path,
    cue_bin: str | None,
    timeout: float,
) -> VectorOutcome:
    scope = vec["scope"]
    kind = vec["kind"]
    run_oracle = mode == "oracle" and scope in ("common", "known_diff")

    try:
        if kind == "export":
            outcome = run_export_case(
                vec,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
            )
        elif kind == "vet":
            outcome = run_vet_case(
                vec,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
            )
        elif kind == "fmt":
            outcome = run_fmt_case(
                vec,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
            )
        elif kind == "trim":
            outcome = run_trim_case(
                vec,
                cuesmith_bin=cuesmith_bin,
                cue_bin=cue_bin,
                run_oracle=run_oracle,
                timeout=timeout,
            )
        else:
            return VectorOutcome(
                False, f"unsupported kind {kind!r}", runtime_fault=True
            )
    except ValueError as exc:
        return VectorOutcome(False, f"vector validation error: {exc}", runtime_fault=True)

    return apply_known_diff_policy(scope, outcome)


def query_version(cmd: list[str], timeout: float) -> str:
    res = run_tool(cmd, cwd=repo_root(), timeout=timeout)
    if (
        res.timed_out
        or res.returncode != 0
        or res.stdout_utf8_error is not None
        or res.stderr_utf8_error is not None
    ):
        raise SystemExit(
            f"failed to query version via {cmd}: rc={res.returncode} "
            f"stdout_utf8_err={res.stdout_utf8_error!r} "
            f"stderr_utf8_err={res.stderr_utf8_error!r} "
            f"stderr={res.stderr.strip()!r}"
        )
    return res.stdout.strip()


def _make_fake_cli(dirpath: Path, name: str, py_body: str) -> Path:
    """Create a tiny cross-platform executable stub CLI for --self-test."""
    py_path = dirpath / f"{name}.py"
    py_path.write_text(py_body, encoding="utf-8")
    if os.name == "nt":
        wrapper = dirpath / f"{name}.cmd"
        wrapper.write_text(
            f'@"{sys.executable}" "%~dp0{name}.py" %*\r\n', encoding="utf-8"
        )
        return wrapper
    wrapper = dirpath / name
    wrapper.write_text(
        f'#!/bin/sh\nexec "{sys.executable}" "{py_path}" "$@"\n', encoding="utf-8"
    )
    wrapper.chmod(0o755)
    return wrapper


def run_self_test() -> int:
    """Built-in unit tests for differential_oracle.py harness invariants."""
    failures: list[str] = []

    def check(name: str, cond: bool, detail: str = "") -> None:
        if not cond:
            failures.append(f"{name}: {detail}" if detail else name)

    # 1. Strict JSON parsing & equality (bool!=int, 5000-digit Decimal, NaN/Infinity & duplicate key rejection)
    check("bool_true_ne_1", not json_equal_strict(True, 1))
    check("bool_false_ne_0", not json_equal_strict(False, 0))
    check("bool_true_ne_decimal_1", not json_equal_strict(True, Decimal("1")))
    check("decimal_1_eq_1_0", json_equal_strict(Decimal("1"), Decimal("1.0")))
    huge_a = "9" * 5000
    huge_b = "9" * 4999 + "8"
    parsed_a = parse_json_strict(f'{{"n": {huge_a}}}')
    parsed_a2 = parse_json_strict(f'{{"n": {huge_a}}}')
    parsed_b = parse_json_strict(f'{{"n": {huge_b}}}')
    check("huge_5000_digit_eq", json_equal_strict(parsed_a, parsed_a2))
    check("huge_5000_digit_ne", not json_equal_strict(parsed_a, parsed_b))

    for bad_const in ("NaN", "Infinity", "-Infinity", '{"x": NaN}', "[Infinity]"):
        rejected = False
        try:
            parse_json_strict(bad_const)
        except ValueError:
            rejected = True
        check(f"reject_nonstandard_{bad_const}", rejected)

    for dup_json in ('{"x":1,"x":2}', '{"outer":{"k":1,"k":2}}'):
        rejected = False
        try:
            parse_json_strict(dup_json)
        except ValueError:
            rejected = True
        check(f"reject_duplicate_keys_{dup_json}", rejected)

    # Strict UTF-8 stdout/stderr decoding & failure-path UTF-8 / vet --json contracts
    _, utf8_err = _decode_stdout_strict(b"\xff\xfe")
    check("strict_utf8_rejects_bad_bytes", utf8_err is not None)
    ok_txt, ok_err = _decode_stdout_strict("hello 世界".encode("utf-8"))
    check("strict_utf8_accepts_valid", ok_err is None and ok_txt == "hello 世界")

    bad_utf8_err_res = CmdResult(
        ["cuesmith", "export", "main.cue"],
        1,
        "\ufffd",
        "main.cue: x: conflict",
        stdout_utf8_error="invalid UTF-8 on stdout: bad byte",
    )
    err_msg, is_fault = validate_semantic_error(
        bad_utf8_err_res,
        label="cuesmith export",
        is_cuesmith=True,
        expected_exit_code=None,
        expected_error_paths=[],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check(
        "invalid_utf8_stdout_on_exit1_is_runtime_fault",
        err_msg is not None and is_fault,
        f"got=({err_msg!r}, {is_fault!r})",
    )

    bad_utf8_stderr_res = CmdResult(
        ["cuesmith", "export", "main.cue"],
        1,
        "",
        "main.cue: x: \ufffd",
        stderr_utf8_error="invalid UTF-8 on stderr: bad byte",
    )
    err_msg, is_fault = validate_semantic_error(
        bad_utf8_stderr_res,
        label="cuesmith export",
        is_cuesmith=True,
        expected_exit_code=None,
        expected_error_paths=[],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check(
        "invalid_utf8_stderr_on_exit1_is_runtime_fault",
        err_msg is not None and is_fault,
        f"got=({err_msg!r}, {is_fault!r})",
    )

    ok_fail_utf8_res = CmdResult(
        ["cue", "export", "main.cue"],
        1,
        "\ufffd",
        "x: conflict",
        stdout_utf8_error="invalid UTF-8 on stdout: bad byte",
    )
    err_msg, is_fault = classify_ok_failure(ok_fail_utf8_res, "cue export")
    check(
        "invalid_utf8_on_expected_ok_exit1_is_runtime_fault",
        err_msg is not None and is_fault,
        f"got=({err_msg!r}, {is_fault!r})",
    )

    non_json_vet_res = CmdResult(
        ["cuesmith", "vet", "--json", "schema.cue", "data.json"],
        1,
        "NOT VALID JSON",
        "",
    )
    err_msg, is_fault = validate_semantic_error(
        non_json_vet_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=[],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check(
        "vet_json_non_json_on_exit1_is_runtime_fault",
        err_msg is not None and is_fault,
        f"got=({err_msg!r}, {is_fault!r})",
    )

    bad_env_vet_res = CmdResult(
        ["cuesmith", "vet", "--json", "schema.cue", "data.json"],
        1,
        '{"ok":true,"errors":[]}',
        "",
    )
    err_msg, is_fault = validate_semantic_error(
        bad_env_vet_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=[],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check(
        "vet_json_ok_true_on_exit1_fails",
        err_msg is not None and is_fault,
        f"got=({err_msg!r}, {is_fault!r})",
    )

    empty_errs_vet_res = CmdResult(
        ["cuesmith", "vet", "--json", "schema.cue", "data.json"],
        1,
        '{"ok":false,"errors":[]}',
        "",
    )
    err_msg, is_fault = validate_semantic_error(
        empty_errs_vet_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=[],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check(
        "vet_json_empty_errors_on_exit1_fails",
        err_msg is not None and is_fault,
        f"got=({err_msg!r}, {is_fault!r})",
    )

    # Strict vet --json error-item schema validation (malformed items -> runtime_fault=True)
    for bad_name, bad_payload in (
        ("empty_obj", '{"ok":false,"errors":[{}]}'),
        ("non_str_file", '{"ok":false,"errors":[{"file":123,"path":["a"],"kind":"TypeConflict","message":"bad"}]}'),
        ("non_list_path", '{"ok":false,"errors":[{"file":"a.cue","path":"a","kind":"TypeConflict","message":"bad"}]}'),
        ("non_str_path_elem", '{"ok":false,"errors":[{"file":"a.cue","path":[1],"kind":"TypeConflict","message":"bad"}]}'),
        ("empty_kind", '{"ok":false,"errors":[{"file":"a.cue","path":["a"],"kind":"","message":"bad"}]}'),
        ("empty_message", '{"ok":false,"errors":[{"file":"a.cue","path":["a"],"kind":"TypeConflict","message":""}]}'),
        ("missing_column", '{"ok":false,"errors":[{"file":"a.cue","path":["a"],"kind":"TypeConflict","message":"bad","line":1}]}'),
        ("non_int_line", '{"ok":false,"errors":[{"file":"a.cue","path":["a"],"kind":"TypeConflict","message":"bad","line":"1","column":2}]}'),
        ("bool_line", '{"ok":false,"errors":[{"file":"a.cue","path":["a"],"kind":"TypeConflict","message":"bad","line":true,"column":2}]}'),
    ):
        bad_item_res = CmdResult(
            ["cuesmith", "vet", "--json", "schema.cue", "data.json"],
            1,
            bad_payload,
            "",
        )
        err_msg, is_fault = validate_semantic_error(
            bad_item_res,
            label="cuesmith vet",
            is_cuesmith=True,
            expected_exit_code=1,
            expected_error_paths=[],
            expected_json_paths=[],
            expected_json=None,
            has_expected_json=False,
            expected_error_substrings=[],
        )
        check(
            f"vet_json_rejects_malformed_item_{bad_name}",
            err_msg is not None and is_fault,
            f"got=({err_msg!r}, {is_fault!r})",
        )

    valid_span_vet_res = CmdResult(
        ["cuesmith", "vet", "--json", "a.cue", "b.cue"],
        1,
        '{"ok":false,"errors":[{"file":"","path":["a","b"],"kind":"ValueConflict","message":"conflict","line":3,"column":5}]}',
        "",
    )
    err_msg, is_fault = validate_semantic_error(
        valid_span_vet_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=["a.b"],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check(
        "vet_json_accepts_valid_error_item_with_span_and_empty_file",
        err_msg is None and not is_fault,
        f"got=({err_msg!r}, {is_fault!r})",
    )

    # is_vet_json_command checks actual argv before '--' and respects '-d'/'--schema' arity
    check(
        "is_vet_json_flag_before_files",
        is_vet_json_command(["cuesmith", "vet", "--json", "main.cue"], includes_bin=True),
    )
    check(
        "is_vet_json_flag_after_files",
        is_vet_json_command(["cuesmith", "vet", "main.cue", "--json"], includes_bin=True),
    )
    check(
        "is_vet_json_ignores_after_double_dash",
        not is_vet_json_command(
            ["cuesmith", "vet", "--", "--json", "main.cue"], includes_bin=True
        ),
    )
    check(
        "is_vet_json_ignores_schema_flag_value",
        not is_vet_json_command(
            ["cuesmith", "vet", "-d", "--json", "main.cue"], includes_bin=True
        )
        and not is_vet_json_command(
            ["cuesmith", "vet", "--schema", "--json", "main.cue"], includes_bin=True
        ),
    )

    # 2. Structured/prefix error path matching, segment strictness, & known-source prefix stripping
    check("parse_path_nested", parse_cue_error_path("a.b") == ["a", "b"])
    check("parse_path_quoted_dotted", parse_cue_error_path('"a.b"') == ["a.b"])
    check(
        "parse_path_mixed_quoted_index",
        parse_cue_error_path('a."b.c".0') == ["a", "b.c", "0"],
    )

    # Nested ["a", "b"] vs dotted field key ["a.b"] MUST NEVER be conflated
    check(
        "struct_path_nested_matches_dotted_expr",
        matches_structured_error_path("a.b", [{"path": ["a", "b"]}]),
    )
    check(
        "struct_path_nested_ne_quoted_dotted",
        not matches_structured_error_path('"a.b"', [{"path": ["a", "b"]}]),
    )
    check(
        "struct_path_dotted_key_matches_quoted",
        matches_structured_error_path('"a.b"', [{"path": ["a.b"]}]),
    )
    check(
        "struct_path_dotted_key_ne_unquoted_nested",
        not matches_structured_error_path("a.b", [{"path": ["a.b"]}]),
    )
    check(
        "struct_path_mixed_quoted_matches",
        matches_structured_error_path('a."b.c".0', [{"path": ["a", "b.c", "0"]}]),
    )
    check(
        "struct_path_mixed_quoted_ne_flat_dotted",
        not matches_structured_error_path("a.b.c.0", [{"path": ["a", "b.c", "0"]}]),
    )

    # Plain-text extract_diagnostic_paths preserves quoted segments accurately
    check(
        "extract_plaintext_quoted_dotted_key",
        extract_diagnostic_paths('"a.b": conflicting values 1 and 2') == [["a.b"]],
    )
    check(
        "extract_plaintext_nested_path",
        extract_diagnostic_paths("a.b: conflicting values 1 and 2") == [["a", "b"]],
    )
    check(
        "extract_plaintext_mixed_quoted_path",
        extract_diagnostic_paths('a."b.c".0: conflicting values') == [["a", "b.c", "0"]],
    )
    check(
        "plaintext_dotted_key_ne_nested",
        not matches_error_path("a.b", '"a.b": conflicting values 1 and 2')
        and not matches_error_path(
            "a.b",
            'main.cue: "a.b": conflicting values 1 and 2',
            known_sources={"main.cue"},
        ),
    )

    check("path_exact_match", matches_error_path("x", "x: conflicting values"))
    check(
        "path_child_match",
        matches_error_path(
            "x", "main.cue: x.a: conflicting values", known_sources={"main.cue"}
        ),
    )
    check(
        "path_no_filename_match",
        not matches_error_path(
            "x", "x.cue: y: conflicting values", known_sources={"x.cue"}
        ),
    )
    check("path_no_prefix_match", not matches_error_path("x", "xx: conflicting values"))
    check("path_no_suffix_match", not matches_error_path("x", "a.x: conflicting values"))
    check("path_no_hyphen_match", not matches_error_path("x", "x-1: conflicting values"))
    check("path_dotted_match", matches_error_path("server.port", "server.port: invalid"))
    check(
        "path_dotted_no_partial",
        not matches_error_path("server.port", "my_server.port: invalid"),
    )
    check(
        "path_ignores_message_body",
        not matches_error_path("x", 'other: conflicting values "x" and 1'),
    )
    check(
        "path_ignores_message_body_with_file",
        not matches_error_path(
            "x",
            'main.cue: other: conflicting values "x" and 1',
            known_sources={"main.cue"},
        ),
    )
    check(
        "path_ignores_message_body_file_only",
        not matches_error_path(
            "x", 'x.cue: conflicting values "x" and 1', known_sources={"x.cue"}
        ),
    )
    check(
        "path_matches_real_prefix_not_body",
        matches_error_path("other", 'other: conflicting values "x" and 1'),
    )
    check(
        "path_matches_cue_multiline_diag",
        matches_error_path(
            "c.items.0.bad",
            "c.items.0.bad: field not allowed:\n    ./main.cue:2:3\n",
        ),
    )
    check(
        "path_matches_parent_of_list_elem",
        matches_error_path(
            "ports",
            "main.cue: ports.1: value -1 out of bounds",
            known_sources={"main.cue"},
        ),
    )
    check(
        "path_matches_quoted_label",
        matches_error_path(
            '"a.b"',
            'main.cue: "a.b": conflicting values 1 and 2',
            known_sources={"main.cue"},
        ),
    )
    check(
        "path_quoted_label_ne_nested",
        not matches_error_path(
            '"a.b"',
            "main.cue: a.b: conflicting values 1 and 2",
            known_sources={"main.cue"},
        ),
    )
    check(
        "path_matches_stdin_and_format_prefix",
        matches_error_path("x", "cue:-: x: conflicting values")
        and matches_error_path("x", "<stdin>: x.y: conflicting values"),
    )

    # Known-sources prefix stripping: do NOT strip field paths ending in .json when not an input file
    check(
        "source_prefix_preserves_settings_json_field",
        extract_diagnostic_paths(
            "settings.json: conflicting values 1 and 2",
            known_sources={"main.cue"},
        )
        == [["settings", "json"]]
        and matches_error_path(
            "settings.json",
            "settings.json: conflicting values 1 and 2",
            known_sources={"main.cue"},
        ),
    )
    check(
        "source_prefix_strips_known_json_input_file",
        extract_diagnostic_paths(
            "settings.json: port: conflicting values 1 and 2",
            known_sources={"schema.cue", "settings.json"},
        )
        == [["port"]],
    )
    check(
        "source_prefix_strips_dot_slash_normalized_and_unambiguous_basename",
        extract_diagnostic_paths(
            "./sub/data.json: port: invalid", known_sources={"sub/data.json"}
        )
        == [["port"]]
        and extract_diagnostic_paths(
            "data.json: port: invalid", known_sources={"sub/data.json"}
        )
        == [["port"]],
    )
    check(
        "source_prefix_does_not_strip_ambiguous_basename",
        extract_diagnostic_paths(
            "data.json: conflicting values",
            known_sources={"a/data.json", "b/data.json"},
        )
        == [["data", "json"]],
    )
    check(
        "source_prefix_strips_location_prefix",
        extract_diagnostic_paths("main.cue:12:3: x.y: conflicting values")
        == [["x", "y"]],
    )
    check(
        "source_prefix_preserves_quoted_slash_field",
        extract_diagnostic_paths(
            'a."b/c": conflicting values', known_sources={"main.cue"}
        )
        == [["a", "b/c"]],
    )

    vet_json_body_res = CmdResult(
        ["cuesmith", "vet", "--json", "main.cue"],
        1,
        '{"ok":false,"errors":[{"file":"main.cue","path":["other"],"kind":"ValueConflict","message":"conflicting values \\"x\\" and 1"}]}',
        "",
    )
    err_msg, _ = validate_semantic_error(
        vet_json_body_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=["x"],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check("vet_json_error_path_ignores_message_body", err_msg is not None)
    err_msg, _ = validate_semantic_error(
        vet_json_body_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=["other"],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check("vet_json_error_path_matches_structured_path", err_msg is None, f"got={err_msg!r}")

    # vet --json structured path must distinguish ["a.b"] vs ["a", "b"]
    vet_json_dotted_res = CmdResult(
        ["cuesmith", "vet", "--json", "main.cue"],
        1,
        '{"ok":false,"errors":[{"file":"main.cue","path":["a.b"],"kind":"TypeConflict","message":"bad"}]}',
        "",
    )
    err_msg, _ = validate_semantic_error(
        vet_json_dotted_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=["a.b"],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check("vet_json_dotted_key_rejects_unquoted_nested_expected", err_msg is not None)
    err_msg, _ = validate_semantic_error(
        vet_json_dotted_res,
        label="cuesmith vet",
        is_cuesmith=True,
        expected_exit_code=1,
        expected_error_paths=['"a.b"'],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check(
        "vet_json_dotted_key_matches_quoted_expected",
        err_msg is None,
        f"got={err_msg!r}",
    )

    cue_exit2 = CmdResult(["cue"], 2, "", "invalid usage")
    err_msg, is_fault = validate_semantic_error(
        cue_exit2,
        label="cue export",
        is_cuesmith=False,
        expected_exit_code=None,
        expected_error_paths=[],
        expected_json_paths=[],
        expected_json=None,
        has_expected_json=False,
        expected_error_substrings=[],
    )
    check("cue_exit2_is_runtime_fault", err_msg is not None and is_fault)

    # 3. Per-file comment extraction, pattern-label comments & cross-field/list comment-drift detection
    with_str_slashes = '// real\nurl: "https://example.com//not_a_comment" // inline\nraw: #"// raw"#'
    extracted = extract_cue_comments(with_str_slashes)
    check(
        "comments_ignore_strings",
        [c.text for c in extracted] == ["// real", "// inline"],
        f"got={extracted!r}",
    )

    pat_with_comment = "[ // note\n string]: int\n"
    pat_extracted = extract_cue_comments(pat_with_comment)
    check(
        "extract_pattern_label_comment",
        [c.text for c in pat_extracted] == ["// note"],
        f"got={pat_extracted!r}",
    )
    check(
        "catch_pattern_label_comment_drop",
        verify_fmt_comments(
            {"main.cue": pat_with_comment},
            {"main.cue": "[string]: int\n"},
            [],
        )
        is not None,
    )
    check(
        "catch_pattern_label_comment_drift",
        verify_fmt_comments(
            {"main.cue": pat_with_comment},
            {"main.cue": "[string]: int\n// note\n"},
            ["// note"],
        )
        is not None,
    )

    check(
        "catch_list_elem_multiline_comment_drift",
        verify_fmt_comments(
            {"main.cue": "xs: [\n// note\n1,\n2,\n]\n"},
            {"main.cue": "xs: [\n1,\n// note\n2,\n]\n"},
            ["// note"],
        )
        is not None,
    )
    check(
        "catch_list_elem_inline_comment_drift",
        verify_fmt_comments(
            {"main.cue": "xs: [ // note\n 1, 2]\n"},
            {"main.cue": "xs: [1, // note\n 2]\n"},
            ["// note"],
        )
        is not None,
    )
    check(
        "accept_list_elem_preserved_with_trailing_comma",
        verify_fmt_comments(
            {"main.cue": "xs: [ // note\n 1, 2]\n"},
            {"main.cue": "xs: [ // note\n\t1,\n\t2,\n]\n"},
            ["// note"],
        )
        is None,
    )
    check(
        "accept_list_elem_newline_sep_to_comma",
        verify_fmt_comments(
            {"main.cue": "xs: [\n// note\n1\n2\n]\n"},
            {"main.cue": "xs: [\n\t// note\n\t1,\n\t2,\n]\n"},
            ["// note"],
        )
        is None,
    )
    check(
        "accept_list_comprehension_for_kv",
        verify_fmt_comments(
            {"main.cue": "xs: [for i, v in ys {v}]\n"},
            {"main.cue": "xs: [for i, v in ys {v}]\n"},
            [],
        )
        is None,
    )

    orig_leading = "// belongs to a\na: 1\nb: 2\n"
    drifted_leading = "a: 1\n// belongs to a\nb: 2\n"
    check(
        "catch_leading_comment_drift",
        verify_fmt_comments(
            {"main.cue": orig_leading}, {"main.cue": drifted_leading}, ["// belongs to a"]
        )
        is not None,
    )

    orig_inline = "a: 1 // belongs to a\nb: 2\n"
    drifted_inline_to_b = "a: 1\nb: 2 // belongs to a\n"
    drifted_inline_to_standalone = "a: 1\n// belongs to a\nb: 2\n"
    check(
        "catch_inline_drift_onto_b",
        verify_fmt_comments(
            {"main.cue": orig_inline}, {"main.cue": drifted_inline_to_b}, ["// belongs to a"]
        )
        is not None,
    )
    check(
        "catch_inline_drift_to_standalone",
        verify_fmt_comments(
            {"main.cue": orig_inline},
            {"main.cue": drifted_inline_to_standalone},
            ["// belongs to a"],
        )
        is not None,
    )
    check(
        "accept_preserved_ownership",
        verify_fmt_comments(
            {"main.cue": "a:1 // belongs to a\nb:2\n"},
            {"main.cue": "a: 1 // belongs to a\nb: 2\n"},
            ["// belongs to a"],
        )
        is None,
    )

    # Scanner-backed expected_comment_before (must ignore string literals for both comment and target)
    fake_comment_in_str = 's: "// note"\ntarget: 1\n// note\n'
    check(
        "comment_before_rejects_string_literal_comment_list_rule",
        verify_fmt_comments(
            {"main.cue": fake_comment_in_str},
            {"main.cue": fake_comment_in_str},
            ["// note"],
            [["// note", "target"]],
        )
        is not None,
    )
    check(
        "comment_before_rejects_string_literal_comment_dict_rule",
        verify_fmt_comments(
            {"main.cue": fake_comment_in_str},
            {"main.cue": fake_comment_in_str},
            ["// note"],
            [{"comment": "// note", "before": "target"}],
        )
        is not None,
    )
    real_comment_before_target = "// note\ntarget: 1\n"
    check(
        "comment_before_accepts_real_comment_before_target_list_rule",
        verify_fmt_comments(
            {"main.cue": real_comment_before_target},
            {"main.cue": real_comment_before_target},
            ["// note"],
            [["// note", "target"]],
        )
        is None,
    )
    check(
        "comment_before_accepts_real_comment_before_target_dict_rule",
        verify_fmt_comments(
            {"main.cue": real_comment_before_target},
            {"main.cue": real_comment_before_target},
            ["// note"],
            [{"comment": "// note", "before": "target"}],
        )
        is None,
    )
    check(
        "comment_before_rejects_raw_string_comment",
        verify_fmt_comments(
            {"main.cue": 's: #"// note"#\ntarget: 1\n// note\n'},
            {"main.cue": 's: #"// note"#\ntarget: 1\n// note\n'},
            ["// note"],
            [["// note", "target"]],
        )
        is not None,
    )
    check(
        "comment_before_ignores_string_literal_target_before_comment",
        verify_fmt_comments(
            {"main.cue": 's: "target"\n// note\ntarget: 1\n'},
            {"main.cue": 's: "target"\n// note\ntarget: 1\n'},
            ["// note"],
            [["// note", "target"]],
        )
        is None,
    )
    check(
        "comment_before_rejects_target_only_in_string",
        verify_fmt_comments(
            {"main.cue": '// note\ns: "target"\n'},
            {"main.cue": '// note\ns: "target"\n'},
            ["// note"],
            [["// note", "target"]],
        )
        is not None,
    )
    check(
        "comment_before_rejects_partial_identifier_match",
        verify_fmt_comments(
            {"main.cue": "// note\nmy_target: 1\n"},
            {"main.cue": "// note\nmy_target: 1\n"},
            ["// note"],
            [["// note", "target"]],
        )
        is not None,
    )
    check(
        "comment_before_accepts_quoted_field_label_and_multi_token_decl",
        verify_fmt_comments(
            {"main.cue": '// pkg\npackage demo\n// key\n"a.b": 1\n'},
            {"main.cue": '// pkg\npackage demo\n// key\n"a.b": 1\n'},
            ["// pkg", "// key"],
            [["// pkg", "package demo"], ["// key", '"a.b"']],
        )
        is None,
    )

    # 4. known_diff runtime-fault rejection vs clean semantic diff tracking
    timeout_outcome = VectorOutcome(
        passed=False,
        detail="cue: timed out",
        semantic_diff=False,
        runtime_fault=True,
        did_official_compare=True,
    )
    res_timeout = apply_known_diff_policy("known_diff", timeout_outcome)
    check("known_diff_rejects_timeout", not res_timeout.passed)

    crash_outcome = VectorOutcome(
        passed=False,
        detail="cue: abnormal exit/crash code -11",
        semantic_diff=False,
        runtime_fault=True,
        did_official_compare=True,
    )
    res_crash = apply_known_diff_policy("known_diff", crash_outcome)
    check("known_diff_rejects_crash", not res_crash.passed)

    clean_diff = VectorOutcome(
        passed=False,
        detail="oracle mismatch: 'a\\n' != 'a'",
        semantic_diff=True,
        runtime_fault=False,
        did_official_compare=True,
    )
    res_clean = apply_known_diff_policy("known_diff", clean_diff)
    check("known_diff_tracks_clean_semantic_diff", res_clean.passed and res_clean.semantic_diff)

    # 5. Sample/schema collision, path safety, fmt args validation & end-to-end harness checks
    with tempfile.TemporaryDirectory(prefix="mc_selftest_") as td:
        tmp = Path(td)
        for bad_path in (
            "../escape.cue",
            "sub/../../escape.cue",
            "/etc/passwd",
            "\\windows\\win.ini",
            "C:\\temp\\x.cue",
            "C:rel.cue",
            "bad\x00name.cue",
            ".",
        ):
            threw = False
            try:
                safe_rel_path(tmp, bad_path)
            except ValueError:
                threw = True
            check(f"reject_unsafe_path_{bad_path!r}", threw)

        write_dot_threw = False
        try:
            write_case_files(tmp, {".": "a: 1\n"})
        except ValueError:
            write_dot_threw = True
        check("write_case_files_still_rejects_dot", write_dot_threw)

        for ok_input in (
            ".",
            "./",
            ".:alpha",
            "./app",
            "./app:custom",
            "schema",
            "app:worker",
            "cue:main.cue",
            "-",
            "json:-",
        ):
            ok_arg = True
            try:
                validate_input_args(tmp, [ok_input])
            except ValueError:
                ok_arg = False
            check(f"accept_safe_input_arg_{ok_input!r}", ok_arg)

        for bad_input in (
            "",
            "bad\x00name",
            "/etc/passwd",
            "\\windows\\win.ini",
            "C:\\temp\\x.cue",
            "C:rel.cue",
            "C:alpha",
            "../escape",
            "app/../../escape",
            "./../escape:pkg",
            "app:",
            ":alpha",
            "app:bad/name",
            "app:123",
            "app:a:b",
            "cue:../escape.cue",
        ):
            threw = False
            try:
                validate_input_args(tmp, [bad_input])
            except ValueError:
                threw = True
            check(f"reject_unsafe_input_arg_{bad_input!r}", threw)

        for bad_fmt_args in (
            ["extra.cue"],
            ["--", "main.cue"],
            ["--", "../outside.cue"],
            ["../outside.cue"],
            ["--", "cue:../outside.cue"],
            ["cue:main.cue"],
            ["-"],
            ["--unknown-flag"],
            ["--check=true"],
            ["/etc/passwd"],
            ["C:\\outside.cue"],
            ["bad\x00.cue"],
            ["json:data.json"],
        ):
            threw = False
            try:
                validate_fmt_args(bad_fmt_args)
            except ValueError:
                threw = True
            check(f"reject_unsafe_fmt_args_{bad_fmt_args!r}", threw)

        for ok_fmt_args in (
            [],
            ["--check"],
            ["-w"],
            ["--write"],
        ):
            ok_args = True
            try:
                validate_fmt_args(ok_fmt_args)
            except ValueError:
                ok_args = False
            check(f"accept_safe_fmt_args_{ok_fmt_args!r}", ok_args)

        for bad_export_args in (
            ["--", "../outside.cue"],
            ["../outside.cue"],
            ["extra.cue"],
            ["-"],
            ["--"],
            ["-e"],
            ["-e", "--"],
            ["-e="],
            ["--out"],
            ["--out", "xml"],
            ["--out=toml"],
            ["--indent"],
            ["--indent", "-1"],
            ["--out=yaml"],
            ["--out", "cue"],
            ["--indent", "abc"],
            ["--concrete=true"],
            ["-o", "/tmp/pwn.json"],
            ["--outfile", "/tmp/pwn.json"],
            ["--unknown"],
            ["-e", "x", "../outside.cue"],
            ["-e", "bad\x00expr"],
        ):
            threw = False
            try:
                validate_export_args(bad_export_args)
            except ValueError:
                threw = True
            check(f"reject_unsafe_export_args_{bad_export_args!r}", threw)

        for ok_export_args in (
            [],
            ["-e", "app"],
            ["--expression", "a.b"],
            ["-e=app"],
            ["--expression=a.b"],
            ["--out", "json"],
            ["--indent", "2"],
            ["--indent=0"],
            ["--concrete"],
            ["-e", "app", "--out", "json", "--indent", "4", "--concrete"],
        ):
            ok_args = True
            try:
                validate_export_args(ok_export_args)
            except ValueError:
                ok_args = False
            check(f"accept_safe_export_args_{ok_export_args!r}", ok_args)

        schema_dir = tmp / "schema"
        dest_dir = tmp / "dest"
        schema_dir.mkdir()
        dest_dir.mkdir()
        (schema_dir / "schema.cue").write_text("a: int\n", encoding="utf-8")
        collision_caught = False
        try:
            stage_overlay_files(
                schema_dir=schema_dir,
                dest_dir=dest_dir,
                schema_files=["schema.cue"],
                sample_files={"./schema.cue": "a: 1\n"},
            )
        except ValueError:
            collision_caught = True
        check("reject_sample_schema_collision", collision_caught)

        bins_dir = tmp / "bins"
        bins_dir.mkdir()

        # 5a. vet --json on expect=="ok" enforces strict JSON and ok==True even without expected_json
        fake_vet_bad_ok = _make_fake_cli(
            bins_dir,
            "mc_vet_bad_ok",
            "import sys\nprint('not-json')\nsys.exit(0)\n",
        )
        out_vet_bad = run_vet_case(
            {
                "id": "st_vet_bad_ok",
                "scope": "cuesmith_ext",
                "kind": "vet",
                "expect": "ok",
                "cuesmith_args": ["--json"],
                "files": {"a.cue": "a: 1\n"},
            },
            cuesmith_bin=fake_vet_bad_ok,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "vet_json_ok_non_json_is_runtime_fault",
            not out_vet_bad.passed and out_vet_bad.runtime_fault,
            f"got={out_vet_bad!r}",
        )

        fake_vet_false_ok = _make_fake_cli(
            bins_dir,
            "mc_vet_false_ok",
            'import sys\nprint(\'{"ok":false,"errors":[]}\')\nsys.exit(0)\n',
        )
        out_vet_false = run_vet_case(
            {
                "id": "st_vet_false_ok",
                "scope": "cuesmith_ext",
                "kind": "vet",
                "expect": "ok",
                "cuesmith_args": ["--json"],
                "files": {"a.cue": "a: 1\n"},
            },
            cuesmith_bin=fake_vet_false_ok,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "vet_json_ok_false_on_exit0_fails",
            not out_vet_false.passed and out_vet_false.runtime_fault,
            f"got={out_vet_false!r}",
        )

        # 5a2. vet --json passed via input_order=["--json", "a.cue"] MUST be detected as JSON mode
        out_vet_input_order_ok = run_vet_case(
            {
                "id": "st_vet_input_order_json_ok",
                "scope": "cuesmith_ext",
                "kind": "vet",
                "expect": "ok",
                "input_order": ["--json", "a.cue"],
                "files": {"a.cue": "a: 1\n"},
            },
            cuesmith_bin=fake_vet_bad_ok,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "vet_json_detected_from_input_order_ok",
            not out_vet_input_order_ok.passed and out_vet_input_order_ok.runtime_fault,
            f"got={out_vet_input_order_ok!r}",
        )

        fake_vet_malformed_err = _make_fake_cli(
            bins_dir,
            "mc_vet_malformed_err",
            'import sys\nprint(\'{"ok":false,"errors":[{}]}\')\nsys.exit(1)\n',
        )
        out_vet_input_order_err = run_vet_case(
            {
                "id": "st_vet_input_order_json_err",
                "scope": "cuesmith_ext",
                "kind": "vet",
                "expect": "error",
                "input_order": ["--json", "a.cue"],
                "files": {"a.cue": "a: 1 & 2\n"},
            },
            cuesmith_bin=fake_vet_malformed_err,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "vet_json_detected_from_input_order_rejects_malformed_error_item",
            not out_vet_input_order_err.passed and out_vet_input_order_err.runtime_fault,
            f"got={out_vet_input_order_err!r}",
        )

        # 5b. fmt rejects positional args in cuesmith_args/cue_args and unsafe export_args via run_vector
        fake_noop_mc = _make_fake_cli(
            bins_dir,
            "mc_noop",
            "import sys\nsys.exit(0)\n",
        )
        out_unsafe_fmt = run_vector(
            {
                "id": "st_unsafe_fmt_args",
                "scope": "common",
                "kind": "fmt",
                "expect": "ok",
                "cuesmith_args": ["--", "../outside.cue"],
                "files": {"main.cue": "a: 1\n"},
            },
            mode="self",
            cuesmith_bin=fake_noop_mc,
            cue_bin=None,
            timeout=10.0,
        )
        check(
            "fmt_rejects_traversal_in_cuesmith_args",
            not out_unsafe_fmt.passed and out_unsafe_fmt.runtime_fault,
            f"got={out_unsafe_fmt!r}",
        )

        out_extra_fmt = run_vector(
            {
                "id": "st_extra_fmt_args",
                "scope": "common",
                "kind": "fmt",
                "expect": "ok",
                "cuesmith_args": ["extra.cue"],
                "files": {"main.cue": "a: 1\n", "extra.cue": "b: 2\n"},
            },
            mode="self",
            cuesmith_bin=fake_noop_mc,
            cue_bin=None,
            timeout=10.0,
        )
        check(
            "fmt_rejects_positional_file_in_cuesmith_args",
            not out_extra_fmt.passed and out_extra_fmt.runtime_fault,
            f"got={out_extra_fmt!r}",
        )

        out_extra_cue_fmt = run_vector(
            {
                "id": "st_extra_cue_fmt_args",
                "scope": "common",
                "kind": "fmt",
                "expect": "ok",
                "cue_args": ["extra.cue"],
                "files": {"main.cue": "a: 1\n"},
            },
            mode="self",
            cuesmith_bin=fake_noop_mc,
            cue_bin=None,
            timeout=10.0,
        )
        check(
            "fmt_rejects_positional_file_in_cue_args",
            not out_extra_cue_fmt.passed and out_extra_cue_fmt.runtime_fault,
            f"got={out_extra_cue_fmt!r}",
        )

        for idx_ea, bad_ea in enumerate(
            (["--", "../outside.cue"], ["../outside.cue"], ["-o", "/tmp/out.json"])
        ):
            out_bad_ea = run_vector(
                {
                    "id": f"st_bad_export_args_{idx_ea}",
                    "scope": "common",
                    "kind": "fmt",
                    "expect": "ok",
                    "export_args": bad_ea,
                    "files": {"main.cue": "a: 1\n"},
                },
                mode="self",
                cuesmith_bin=fake_noop_mc,
                cue_bin=None,
                timeout=10.0,
            )
            check(
                f"fmt_rejects_unsafe_export_args_{bad_ea!r}",
                not out_bad_ea.passed and out_bad_ea.runtime_fault,
                f"got={out_bad_ea!r}",
            )

        # 5c. known_diff fmt case STILL catches dropped comment even when pre-fmt has oracle semantic diff
        fake_mc_drop_comment = _make_fake_cli(
            bins_dir,
            "mc_drop_comment",
            """import sys
from pathlib import Path
cmd = sys.argv[1]
if cmd == "export":
    print('{"m":"a: 1"}')
    sys.exit(0)
if cmd == "fmt":
    args = sys.argv[2:]
    if "--check" in args:
        sys.exit(0)
    for f in args:
        if not f.startswith("-"):
            Path(f).write_bytes(b"m: 1\\n")
    sys.exit(0)
sys.exit(2)
""",
        )
        fake_cue_diff = _make_fake_cli(
            bins_dir,
            "cue_diff",
            """import sys
if sys.argv[1] == "export":
    print('{"m":"a: 1\\\\n"}')
    sys.exit(0)
sys.exit(2)
""",
        )
        out_kd_broken_fmt = run_vector(
            {
                "id": "st_kd_broken_fmt",
                "scope": "known_diff",
                "kind": "fmt",
                "expect": "ok",
                "files": {"main.cue": "// must keep\nm: 1\n"},
                "expected_comments": ["// must keep"],
                "expected_json": {"m": "a: 1"},
            },
            mode="oracle",
            cuesmith_bin=fake_mc_drop_comment,
            cue_bin=str(fake_cue_diff),
            timeout=10.0,
        )
        check(
            "known_diff_still_catches_fmt_comment_loss",
            not out_kd_broken_fmt.passed
            and out_kd_broken_fmt.did_official_compare
            and "comment" in out_kd_broken_fmt.detail,
            f"got={out_kd_broken_fmt!r}",
        )

        # Clean known_diff fmt case where fmt preserves comment & idempotence -> tracked as known_diff
        fake_mc_good_fmt = _make_fake_cli(
            bins_dir,
            "mc_good_fmt",
            """import sys
from pathlib import Path
cmd = sys.argv[1]
if cmd == "export":
    print('{"m":"a: 1"}')
    sys.exit(0)
if cmd == "fmt":
    args = sys.argv[2:]
    if "--check" in args:
        sys.exit(0)
    for f in args:
        if not f.startswith("-"):
            Path(f).write_bytes(b"// must keep\\nm: 1\\n")
    sys.exit(0)
sys.exit(2)
""",
        )
        out_kd_clean_fmt = run_vector(
            {
                "id": "st_kd_clean_fmt",
                "scope": "known_diff",
                "kind": "fmt",
                "expect": "ok",
                "files": {"main.cue": "// must keep\nm:1\n"},
                "expected_comments": ["// must keep"],
                "expected_json": {"m": "a: 1"},
            },
            mode="oracle",
            cuesmith_bin=fake_mc_good_fmt,
            cue_bin=str(fake_cue_diff),
            timeout=10.0,
        )
        check(
            "known_diff_tracks_clean_fmt_after_local_checks",
            out_kd_clean_fmt.passed
            and out_kd_clean_fmt.semantic_diff
            and out_kd_clean_fmt.did_official_compare,
            f"got={out_kd_clean_fmt!r}",
        )

        # 5d. did_official_compare preserved when post-fmt cuesmith export fails locally
        fake_mc_post_fail = _make_fake_cli(
            bins_dir,
            "mc_post_fail",
            """import sys
from pathlib import Path
cmd = sys.argv[1]
if cmd == "export":
    txt = Path("main.cue").read_text(encoding="utf-8")
    if "a: 1" in txt:
        sys.stderr.write("main.cue: a: post-fmt failure\\n")
        sys.exit(1)
    print('{"a":1}')
    sys.exit(0)
if cmd == "fmt":
    args = sys.argv[2:]
    if "--check" in args:
        sys.exit(0)
    for f in args:
        if not f.startswith("-"):
            Path(f).write_bytes(b"a: 1\\n")
    sys.exit(0)
sys.exit(2)
""",
        )
        fake_cue_ok = _make_fake_cli(
            bins_dir,
            "cue_ok",
            """import sys
if sys.argv[1] == "export":
    print('{"a":1}')
    sys.exit(0)
sys.exit(2)
""",
        )
        out_post_fail = run_fmt_case(
            {
                "id": "st_post_fmt_fail",
                "scope": "common",
                "kind": "fmt",
                "expect": "ok",
                "files": {"main.cue": "a:1\n"},
            },
            cuesmith_bin=fake_mc_post_fail,
            cue_bin=str(fake_cue_ok),
            run_oracle=True,
            timeout=10.0,
        )
        check(
            "fmt_preserves_did_official_compare_on_post_fmt_failure",
            not out_post_fail.passed and out_post_fail.did_official_compare,
            f"got={out_post_fail!r}",
        )

        # 5e. YAML round-trip does NOT clobber input file named '_mc_yaml_rt.yaml' before official cue runs
        fake_mc_yaml = _make_fake_cli(
            bins_dir,
            "mc_yaml",
            """import sys
from pathlib import Path
args = sys.argv[1:]
if "--out" in args and args[args.index("--out") + 1] == "yaml":
    content = Path("_mc_yaml_rt.yaml").read_text(encoding="utf-8")
    if "x:" not in content:
        sys.stderr.write("missing x:\\n")
        sys.exit(1)
    sys.stdout.write("y: 1\\n")
    sys.exit(0)
if "--out" in args and args[args.index("--out") + 1] == "json":
    target = args[-1]
    content = Path(target).read_text(encoding="utf-8")
    if content.strip() != "y: 1":
        sys.stderr.write(f"unexpected roundtrip content: {content!r}\\n")
        sys.exit(1)
    print('{"y":1}')
    sys.exit(0)
sys.exit(2)
""",
        )
        fake_cue_yaml = _make_fake_cli(
            bins_dir,
            "cue_yaml",
            """import sys
from pathlib import Path
args = sys.argv[1:]
if "--out" in args and args[args.index("--out") + 1] == "yaml":
    content = Path("_mc_yaml_rt.yaml").read_text(encoding="utf-8")
    if content != "x:\\n  y: 1\\n":
        sys.stderr.write(f"input _mc_yaml_rt.yaml was clobbered: {content!r}\\n")
        sys.exit(1)
    sys.stdout.write("y: 1\\n")
    sys.exit(0)
if "--out" in args and args[args.index("--out") + 1] == "json":
    content = Path(args[-1]).read_text(encoding="utf-8")
    if content.strip() != "y: 1":
        sys.stderr.write(f"unexpected yaml content: {content!r}\\n")
        sys.exit(1)
    print('{"y":1}')
    sys.exit(0)
sys.exit(2)
""",
        )
        out_yaml_rt = run_export_case(
            {
                "id": "st_yaml_rt_no_clobber",
                "scope": "common",
                "kind": "export",
                "expect": "ok",
                "cuesmith_args": ["--out", "yaml", "-e", "x"],
                "files": {"_mc_yaml_rt.yaml": "x:\n  y: 1\n"},
                "expected_json": {"y": 1},
            },
            cuesmith_bin=fake_mc_yaml,
            cue_bin=str(fake_cue_yaml),
            run_oracle=True,
            timeout=10.0,
        )
        check(
            "yaml_roundtrip_does_not_clobber_input_file",
            out_yaml_rt.passed and out_yaml_rt.did_official_compare,
            f"got={out_yaml_rt!r}",
        )

        # Round 4B regression checks:
        # 1) Overlay sample filenames starting with '-' (e.g. '--out=json') rejected
        flag_sample_rejected = False
        try:
            stage_overlay_files(
                schema_dir=schema_dir,
                dest_dir=tmp / "dest_flag_sample",
                schema_files=["schema.cue"],
                sample_files={"good.cue": "a: 1\n", "--out=json": "a: \"bad\"\n"},
            )
        except ValueError:
            flag_sample_rejected = True
        check("reject_flag_like_overlay_sample_filename", flag_sample_rejected)

        # 2) Standard fmt rejects mixing stdin '-' into input_order
        stdin_mix_rejected = False
        try:
            run_fmt_case(
                {
                    "id": "st_fmt_reject_stdin_mix",
                    "scope": "common",
                    "kind": "fmt",
                    "expect": "ok",
                    "files": {"main.cue": "a: 1\n"},
                    "input_order": ["main.cue", "-"],
                    "stdin": "invalid {{{",
                },
                cuesmith_bin=fake_mc_yaml,
                cue_bin=None,
                run_oracle=False,
                timeout=10.0,
            )
        except ValueError:
            stdin_mix_rejected = True
        check("reject_standard_fmt_mixing_stdin", stdin_mix_rejected)

        # 3) Duplicate target in expected_comment_before must require comment before FIRST target
        dup_target_orig = {"main.cue": "a: {\n\ttarget: 1\n}\n// note\nb: {\n\ttarget: 2\n}\n"}
        dup_target_err = verify_fmt_comments(
            dup_target_orig,
            dup_target_orig,
            expected_comments=["// note"],
            expected_comment_before=[["// note", "target"]],
        )
        check(
            "expected_comment_before_checks_first_target_not_later_duplicate",
            dup_target_err is not None,
            f"got={dup_target_err!r}",
        )

        # 4) Plain-text diagnostic where field path equals known input filename 'settings.json'
        same_name_paths = extract_diagnostic_paths(
            'settings.json: conflicting values "a" and int:\n    ./settings.json:1:1\n',
            known_sources={"settings.json"},
        )
        check(
            "extract_diagnostic_paths_preserves_field_matching_filename",
            same_name_paths == [["settings", "json"]],
            f"got={same_name_paths!r}",
        )
        prefixed_file_paths = extract_diagnostic_paths(
            'settings.json: port: conflicting values "a" and int\n',
            known_sources={"settings.json"},
        )
        check(
            "extract_diagnostic_paths_strips_true_filename_prefix",
            prefixed_file_paths == [["port"]],
            f"got={prefixed_file_paths!r}",
        )

        # 6) Trim harness validation and run_trim_case self-tests
        for bad_trim_args in (
            ["extra.cue"],
            ["--", "main.cue"],
            ["--unknown-flag"],
            ["--write=true"],
            ["--check=true"],
            ["bad\x00.cue"],
            ["-"],
        ):
            threw = False
            try:
                validate_trim_args(bad_trim_args)
            except ValueError:
                threw = True
            check(f"reject_unsafe_trim_args_{bad_trim_args!r}", threw)

        for ok_trim_args in (
            [],
            ["--write"],
            ["-w"],
            ["--check"],
            ["--diff"],
        ):
            ok_args = True
            try:
                validate_trim_args(ok_trim_args)
            except ValueError:
                ok_args = False
            check(f"accept_safe_trim_args_{ok_trim_args!r}", ok_args)

        # 6a. Passing trim --write + semantic equivalence + idempotence + oracle compare
        fake_mc_trim_ok = _make_fake_cli(
            bins_dir,
            "mc_trim_ok",
            """import sys
from pathlib import Path
cmd = sys.argv[1]
if cmd == "export":
    txt = Path("main.cue").read_text(encoding="utf-8")
    if "port: 8080" in txt or "name: \\"api\\"" in txt:
        print('{"api":{"name":"api","port":8080}}')
        sys.exit(0)
    sys.exit(1)
if cmd == "trim":
    args = sys.argv[2:]
    if "--check" in args:
        txt = Path("main.cue").read_text(encoding="utf-8")
        sys.exit(1 if "port: 8080" in txt else 0)
    if "--write" in args or "-w" in args:
        Path("main.cue").write_bytes(b'#Svc: {\\n\\tname: string\\n\\tport: *8080 | int\\n}\\napi: #Svc & {\\n\\tname: "api"\\n}\\n')
        sys.exit(0)
sys.exit(2)
""",
        )
        fake_cue_trim_ok = _make_fake_cli(
            bins_dir,
            "cue_trim_ok",
            """import sys
from pathlib import Path
cmd = sys.argv[1]
if cmd == "export":
    print('{"api":{"name":"api","port":8080}}')
    sys.exit(0)
if cmd == "trim":
    Path("main.cue").write_bytes(b'#Svc: {\\n\\tname: string\\n\\tport: *8080 | int\\n}\\napi: #Svc & {\\n\\tname: "api"\\n}\\n')
    sys.exit(0)
sys.exit(2)
""",
        )
        trim_src = '#Svc: {\n\tname: string\n\tport: *8080 | int\n}\napi: #Svc & {\n\tname: "api"\n\tport: 8080\n}\n'
        trim_exp = '#Svc: {\n\tname: string\n\tport: *8080 | int\n}\napi: #Svc & {\n\tname: "api"\n}\n'
        out_trim_ok = run_vector(
            {
                "id": "st_trim_ok",
                "scope": "common",
                "kind": "trim",
                "expect": "ok",
                "files": {"main.cue": trim_src},
                "expected_trimmed_files": {"main.cue": trim_exp},
                "expected_json": {"api": {"name": "api", "port": 8080}},
            },
            mode="oracle",
            cuesmith_bin=fake_mc_trim_ok,
            cue_bin=str(fake_cue_trim_ok),
            timeout=10.0,
        )
        check(
            "trim_write_idempotent_equiv_and_oracle_pass",
            out_trim_ok.passed and out_trim_ok.did_official_compare,
            f"got={out_trim_ok!r}",
        )

        # 6b. Catching semantic equivalence drift after trim --write
        fake_mc_trim_drift = _make_fake_cli(
            bins_dir,
            "mc_trim_drift",
            """import sys
from pathlib import Path
cmd = sys.argv[1]
if cmd == "export":
    txt = Path("main.cue").read_text(encoding="utf-8")
    if "port: 9090" in txt:
        print('{"api":{"name":"api","port":9090}}')
    else:
        print('{"api":{"name":"api","port":8080}}')
    sys.exit(0)
if cmd == "trim":
    args = sys.argv[2:]
    if "--check" in args:
        sys.exit(0)
    Path("main.cue").write_bytes(b'#Svc: {\\n\\tname: string\\n\\tport: *8080 | int\\n}\\napi: #Svc & {\\n\\tname: "api"\\n}\\n')
    sys.exit(0)
sys.exit(2)
""",
        )
        out_trim_drift = run_trim_case(
            {
                "id": "st_trim_drift",
                "scope": "common",
                "kind": "trim",
                "expect": "ok",
                "files": {
                    "main.cue": '#Svc: {\n\tname: string\n\tport: *8080 | int\n}\napi: #Svc & {\n\tname: "api"\n\tport: 9090\n}\n'
                },
            },
            cuesmith_bin=fake_mc_trim_drift,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "trim_catches_semantic_equivalence_drift",
            not out_trim_drift.passed
            and not out_trim_drift.runtime_fault
            and "altered export semantics" in out_trim_drift.detail,
            f"got={out_trim_drift!r}",
        )

        # 6c. Catching non-idempotence (--check exits 1 after --write)
        fake_mc_trim_nonidemp = _make_fake_cli(
            bins_dir,
            "mc_trim_nonidemp",
            """import sys
from pathlib import Path
cmd = sys.argv[1]
if cmd == "export":
    print('{"api":{"name":"api","port":8080}}')
    sys.exit(0)
if cmd == "trim":
    args = sys.argv[2:]
    if "--check" in args:
        print("main.cue")
        sys.exit(1)
    Path("main.cue").write_bytes(b'#Svc: {\\n\\tname: string\\n\\tport: *8080 | int\\n}\\napi: #Svc & {\\n\\tname: "api"\\n}\\n')
    sys.exit(0)
sys.exit(2)
""",
        )
        out_trim_nonidemp = run_trim_case(
            {
                "id": "st_trim_nonidemp",
                "scope": "common",
                "kind": "trim",
                "expect": "ok",
                "files": {"main.cue": trim_src},
            },
            cuesmith_bin=fake_mc_trim_nonidemp,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "trim_catches_non_idempotence",
            not out_trim_nonidemp.passed
            and "not idempotent" in out_trim_nonidemp.detail,
            f"got={out_trim_nonidemp!r}",
        )

        # 6d. trim --check leaves files unchanged (and catches buggy mutation)
        fake_mc_trim_check_clean = _make_fake_cli(
            bins_dir,
            "mc_trim_check_clean",
            """import sys
if sys.argv[1] == "trim" and "--check" in sys.argv[2:]:
    print("main.cue")
    sys.exit(1)
sys.exit(2)
""",
        )
        out_trim_check_err = run_trim_case(
            {
                "id": "st_trim_check_err",
                "scope": "cuesmith_ext",
                "kind": "trim",
                "expect": "error",
                "expected_exit_code": 1,
                "cuesmith_args": ["--check"],
                "expected_stdout_substrings": ["main.cue"],
                "verify_unchanged": True,
                "files": {"main.cue": trim_src},
            },
            cuesmith_bin=fake_mc_trim_check_clean,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "trim_check_error_passes_when_files_unchanged",
            out_trim_check_err.passed,
            f"got={out_trim_check_err!r}",
        )

        out_trim_check_ok_rc1 = run_trim_case(
            {
                "id": "st_trim_check_ok_rc1",
                "scope": "cuesmith_ext",
                "kind": "trim",
                "expect": "ok",
                "expected_exit_code": 1,
                "cuesmith_args": ["--check"],
                "expected_stdout_substrings": ["main.cue"],
                "files": {"main.cue": trim_src},
            },
            cuesmith_bin=fake_mc_trim_check_clean,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "trim_check_ok_rc1_passes_when_files_unchanged",
            out_trim_check_ok_rc1.passed,
            f"got={out_trim_check_ok_rc1!r}",
        )

        fake_mc_trim_check_mutates = _make_fake_cli(
            bins_dir,
            "mc_trim_check_mutates",
            """import sys
from pathlib import Path
if sys.argv[1] == "trim" and "--check" in sys.argv[2:]:
    Path("main.cue").write_bytes(b"corrupted: 1\\n")
    print("main.cue")
    sys.exit(1)
sys.exit(2)
""",
        )
        out_trim_check_mut = run_trim_case(
            {
                "id": "st_trim_check_mut",
                "scope": "cuesmith_ext",
                "kind": "trim",
                "expect": "error",
                "expected_exit_code": 1,
                "cuesmith_args": ["--check"],
                "verify_unchanged": True,
                "files": {"main.cue": trim_src},
            },
            cuesmith_bin=fake_mc_trim_check_mutates,
            cue_bin=None,
            run_oracle=False,
            timeout=10.0,
        )
        check(
            "trim_check_catches_unexpected_disk_mutation",
            not out_trim_check_mut.passed
            and "remain unchanged" in out_trim_check_mut.detail,
            f"got={out_trim_check_mut!r}",
        )

        # Official-cue-specific diagnostic assertion overrides (e.g. cycle error without field path)
        fake_mc_cycle = _make_fake_cli(
            bins_dir,
            "mc_cycle_err",
            """import sys
sys.stderr.write("x: cycle error in field x\\n")
sys.exit(1)
""",
        )
        fake_cue_cycle = _make_fake_cli(
            bins_dir,
            "cue_cycle_err",
            """import sys
sys.stderr.write("cycle error:\\n    ./main.cue:1:4\\n")
sys.exit(1)
""",
        )
        fake_cue_wrong_err = _make_fake_cli(
            bins_dir,
            "cue_wrong_err",
            """import sys
sys.stderr.write("some other error\\n")
sys.exit(1)
""",
        )
        fake_cue_exit0 = _make_fake_cli(
            bins_dir,
            "cue_exit0_err",
            """import sys
print('{"x": 1}')
sys.exit(0)
""",
        )
        cycle_vec = {
            "id": "st_cue_cycle_override",
            "scope": "common",
            "kind": "export",
            "expect": "error",
            "files": {"main.cue": "x: x + 1\n"},
            "expected_error_paths": ["x"],
            "cue_expected_error_paths": [],
            "cue_expected_error_substrings": ["cycle error"],
        }
        out_cycle_ok = run_export_case(
            cycle_vec,
            cuesmith_bin=fake_mc_cycle,
            cue_bin=str(fake_cue_cycle),
            run_oracle=True,
            timeout=10.0,
        )
        check(
            "cue_override_passes_when_cue_matches_substring",
            out_cycle_ok.passed and out_cycle_ok.did_official_compare,
            f"got={out_cycle_ok!r}",
        )
        out_cycle_missing_sub = run_export_case(
            cycle_vec,
            cuesmith_bin=fake_mc_cycle,
            cue_bin=str(fake_cue_wrong_err),
            run_oracle=True,
            timeout=10.0,
        )
        check(
            "cue_override_fails_when_cue_lacks_substring",
            not out_cycle_missing_sub.passed
            and "expected error substring" in out_cycle_missing_sub.detail,
            f"got={out_cycle_missing_sub!r}",
        )
        out_cycle_exit0 = run_export_case(
            cycle_vec,
            cuesmith_bin=fake_mc_cycle,
            cue_bin=str(fake_cue_exit0),
            run_oracle=True,
            timeout=10.0,
        )
        check(
            "cue_override_fails_when_cue_exits_zero",
            not out_cycle_exit0.passed and "exited 0" in out_cycle_exit0.detail,
            f"got={out_cycle_exit0!r}",
        )
        suite_bad_override = tmp / "bad_cue_override_suite"
        suite_bad_override.mkdir()
        (suite_bad_override / "01.json").write_text(
            json.dumps(
                [
                    {
                        "id": "bad_override_missing_sub",
                        "scope": "common",
                        "kind": "export",
                        "expect": "error",
                        "files": {"main.cue": "x: x + 1\n"},
                        "expected_error_paths": ["x"],
                        "cue_expected_error_paths": [],
                    }
                ]
            ),
            encoding="utf-8",
        )
        try:
            load_vectors(suite_bad_override)
            check("load_vectors_rejects_empty_cue_paths_without_substrings", False, "unexpectedly passed")
        except SystemExit:
            check("load_vectors_rejects_empty_cue_paths_without_substrings", True)

    if failures:
        print(f"SELF-TEST FAILED ({len(failures)} failures):")
        for f in failures:
            print(f"  - {f}")
        return 1
    print("SELF-TEST PASSED: all differential_oracle harness checks succeeded.")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="CueSmith differential oracle and self-check test runner."
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run built-in unit tests for the differential oracle harness and exit.",
    )
    parser.add_argument(
        "--mode",
        choices=("auto", "self", "oracle"),
        default="auto",
        help="Execution mode: auto (oracle if cue found else self), self, or oracle (fail if cue missing).",
    )
    parser.add_argument(
        "--cuesmith-bin",
        type=Path,
        default=None,
        help="Path to cuesmith binary (default: build via scripts/build_cli.py).",
    )
    parser.add_argument(
        "--cue-bin",
        type=str,
        default=None,
        help="Path or command name for official cue binary (default: cue in PATH).",
    )
    parser.add_argument(
        "--suite-dir",
        type=Path,
        default=repo_root() / "testdata" / "oracle",
        help="Directory containing differential test vector JSON files.",
    )
    parser.add_argument(
        "--filter",
        type=str,
        default=None,
        help="Optional substring filter matched against vector 'id'.",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=15.0,
        help="Per-command timeout in seconds (default: 15).",
    )
    parser.add_argument(
        "--report-json",
        type=Path,
        default=None,
        help="Optional path to write structured JSON summary report.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_test()

    cue_bin = resolve_cue_binary(args.cue_bin)
    if args.mode == "oracle":
        if cue_bin is None:
            raise SystemExit(
                "ERROR: --mode oracle requested, but official 'cue' binary was not found. "
                "Install CUE CLI or pass --cue-bin PATH."
            )
        effective_mode = "oracle"
    elif args.mode == "self":
        effective_mode = "self"
    else:
        effective_mode = "oracle" if cue_bin is not None else "self"

    cuesmith_bin = resolve_cuesmith_binary(args.cuesmith_bin)
    cuesmith_ver = query_version([str(cuesmith_bin), "--version"], timeout=args.timeout)
    cue_ver: str | None = None
    if effective_mode == "oracle":
        assert cue_bin is not None
        cue_ver = query_version([cue_bin, "version"], timeout=args.timeout)

    print(f"=== CueSmith Differential Oracle Runner (mode={effective_mode}) ===")
    print(f"cuesmith binary : {cuesmith_bin}")
    print(f"cuesmith version: {cuesmith_ver}")
    if effective_mode == "oracle":
        print(f"cue binary     : {cue_bin}")
        print("cue version    :")
        for line in (cue_ver or "").splitlines():
            print(f"  {line}")
    else:
        print("cue binary     : (not run in self mode)")

    vectors = load_vectors(args.suite_dir)
    if args.filter:
        vectors = [v for v in vectors if args.filter in v["id"]]
    if not vectors:
        raise SystemExit(f"no test vectors matched (filter={args.filter!r})")

    counts = {
        "official_common_pass": 0,
        "official_common_total": 0,
        "self_common_pass": 0,
        "self_common_total": 0,
        "ext_pass": 0,
        "ext_total": 0,
        "known_diff_pass": 0,
        "known_diff_total": 0,
        "known_diff_oracle_diverged": 0,
    }
    failures: list[dict[str, Any]] = []
    results_log: list[dict[str, Any]] = []

    t0 = time.monotonic()
    for vec in vectors:
        vid = vec["id"]
        scope = vec["scope"]
        outcome = run_vector(
            vec,
            mode=effective_mode,
            cuesmith_bin=cuesmith_bin,
            cue_bin=cue_bin,
            timeout=args.timeout,
        )

        if scope == "common":
            if outcome.did_official_compare:
                counts["official_common_total"] += 1
                if outcome.passed:
                    counts["official_common_pass"] += 1
            else:
                counts["self_common_total"] += 1
                if outcome.passed:
                    counts["self_common_pass"] += 1
        elif scope == "cuesmith_ext":
            counts["ext_total"] += 1
            if outcome.passed:
                counts["ext_pass"] += 1
        else:
            counts["known_diff_total"] += 1
            if outcome.passed:
                counts["known_diff_pass"] += 1
            if outcome.semantic_diff:
                counts["known_diff_oracle_diverged"] += 1

        rec = {
            "id": vid,
            "file": vec["_source_file"],
            "scope": scope,
            "kind": vec["kind"],
            "expect": vec["expect"],
            "passed": outcome.passed,
            "oracle_diff": outcome.semantic_diff,
            "runtime_fault": outcome.runtime_fault,
            "did_official_compare": outcome.did_official_compare,
            "detail": outcome.detail,
        }
        results_log.append(rec)
        if not outcome.passed:
            failures.append(rec)
            print(
                f"FAIL [{scope}/{vec['kind']}] {vid} ({vec['_source_file']}): {outcome.detail}"
            )

    elapsed = time.monotonic() - t0
    print("")
    if effective_mode == "oracle":
        print(
            f"Official common subset (cuesmith vs cue): "
            f"{counts['official_common_pass']}/{counts['official_common_total']} PASS"
        )
        if counts["self_common_total"] > 0:
            print(
                f"Uncompared common vectors (self only): "
                f"{counts['self_common_pass']}/{counts['self_common_total']} PASS"
            )
    else:
        print(
            f"Self-check common subset (cuesmith only; official cue not run): "
            f"{counts['self_common_pass']}/{counts['self_common_total']} PASS"
        )
    print(
        f"CueSmith extensions (self): "
        f"{counts['ext_pass']}/{counts['ext_total']} PASS"
    )
    print(
        f"Known version diffs (tracked): "
        f"{counts['known_diff_total']} "
        f"(cuesmith self-pass: {counts['known_diff_pass']}/{counts['known_diff_total']}, "
        f"oracle diverged: {counts['known_diff_oracle_diverged']})"
    )
    print(f"Total vectors executed: {len(vectors)} in {elapsed:.2f}s")

    if args.report_json is not None:
        report_payload = {
            "mode": effective_mode,
            "cuesmith_version": cuesmith_ver,
            "cue_version": cue_ver,
            "suite_dir": str(args.suite_dir),
            "elapsed_seconds": round(elapsed, 3),
            "summary": {
                "official_common_pass": counts["official_common_pass"],
                "official_common_total": counts["official_common_total"],
                "self_common_pass": counts["self_common_pass"],
                "self_common_total": counts["self_common_total"],
                "cuesmith_ext_pass": counts["ext_pass"],
                "cuesmith_ext_total": counts["ext_total"],
                "known_diff_total": counts["known_diff_total"],
                "known_diff_pass": counts["known_diff_pass"],
                "known_diff_oracle_diverged": counts["known_diff_oracle_diverged"],
                "failures": len(failures),
            },
            "results": results_log,
        }
        args.report_json.parent.mkdir(parents=True, exist_ok=True)
        args.report_json.write_text(
            json.dumps(report_payload, indent=2) + "\n", encoding="utf-8"
        )

    return 0 if not failures else 1


if __name__ == "__main__":
    raise SystemExit(main())
