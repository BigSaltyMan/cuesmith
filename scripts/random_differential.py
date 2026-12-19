#!/usr/bin/env python3
"""Randomized and fixed-manifest differential testing for CueSmith vs official CUE.

Zero third-party dependencies: Python standard library only.

The harness is intentionally strict about JSON semantics:
  * numbers are compared as exact Decimal values (never float),
  * booleans are never conflated with numbers,
  * duplicate JSON object keys and non-standard JSON constants are rejected,
  * object key sets and list length/order are compared exactly.

It also keeps the non-zero exit classes distinct: semantic rejection, host/usage
I/O errors, timeouts, and crashes are reported separately.  Inputs rejected by
both tools are never counted as semantic matches.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from decimal import Decimal
from pathlib import Path
from typing import Any, Callable, Iterable, Sequence

GENERATOR_VERSION = "cuesmith-v035-rdiff-1"
SCHEMA_VERSION = 1

USAGE_IO_MARKERS = (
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
    "permission denied",
    "usage:",
)

CAT_MATCH = "both_success_match"
CAT_SILENT = "silent_mismatch"
CAT_WRONG_ACCEPT = "wrong_accept"
CAT_WRONG_REJECT = "wrong_reject"
CAT_BOTH_REJECT = "both_reject"
CAT_DIAGNOSTIC_MISMATCH = "diagnostic_mismatch"
CAT_HOST_IO = "host_io_error"
CAT_TIMEOUT = "timeout"
CAT_CRASH = "crash"
CAT_RUNTIME_FAULT = "runtime_fault"
CAT_UNKNOWN_REJECT = "unknown_reject"
CAT_FLAKY = "flaky"
CAT_MANIFEST_INVALID = "manifest_invalid"

FAILURE_CATEGORIES = frozenset(
    {
        CAT_SILENT,
        CAT_WRONG_ACCEPT,
        CAT_WRONG_REJECT,
        CAT_DIAGNOSTIC_MISMATCH,
        CAT_TIMEOUT,
        CAT_CRASH,
        CAT_HOST_IO,
        CAT_RUNTIME_FAULT,
        CAT_UNKNOWN_REJECT,
        CAT_FLAKY,
        CAT_MANIFEST_INVALID,
    }
)

DIAG_SYNTAX = "SyntaxError"
DIAG_UNDEFINED = "UndefinedRef"
DIAG_CONFLICT = "ValueConflict"
DIAG_INCOMPLETE = "Incomplete"
DIAG_CYCLE = "CycleError"
DIAG_RESOURCE = "ResourceLimit"
DIAG_STATIC = "StaticError"
DIAG_UNKNOWN = "UnknownReject"
DIAG_KINDS = frozenset(
    {
        DIAG_SYNTAX,
        DIAG_UNDEFINED,
        DIAG_CONFLICT,
        DIAG_INCOMPLETE,
        DIAG_CYCLE,
        DIAG_RESOURCE,
        DIAG_STATIC,
        DIAG_UNKNOWN,
    }
)


# ---------------------------------------------------------------------------
# Strict JSON comparison
# ---------------------------------------------------------------------------


class StrictJsonError(ValueError):
    pass


def _reject_nonstandard_json_constant(token: str) -> Any:
    raise StrictJsonError(f"non-standard JSON constant not allowed: {token!r}")


def _reject_duplicate_json_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for key, value in pairs:
        if key in out:
            raise StrictJsonError(f"duplicate JSON object key not allowed: {key!r}")
        out[key] = value
    return out


def parse_json_strict(text: str) -> Any:
    return json.loads(
        text,
        parse_float=Decimal,
        parse_int=Decimal,
        parse_constant=_reject_nonstandard_json_constant,
        object_pairs_hook=_reject_duplicate_json_keys,
    )


def _is_json_number(value: Any) -> bool:
    return not isinstance(value, bool) and isinstance(value, (int, Decimal))


def _to_decimal(value: Any) -> Decimal | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, Decimal):
        return value if value.is_finite() else None
    if isinstance(value, int):
        return Decimal(value)
    if isinstance(value, float):
        # Never used by strict JSON parsing; kept only for defensive equality.
        return Decimal(str(value)) if value == value and value not in (
            float("inf"),
            float("-inf"),
        ) else None
    return None


def json_equal_strict(a: Any, b: Any) -> bool:
    """Strict typed JSON equality using exact Decimal arithmetic."""
    if type(a) is bool or type(b) is bool:
        return type(a) is bool and type(b) is bool and a is b
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, str) or isinstance(b, str):
        return isinstance(a, str) and isinstance(b, str) and a == b
    if _is_json_number(a) or _is_json_number(b):
        if not (_is_json_number(a) and _is_json_number(b)):
            return False
        da = _to_decimal(a)
        db = _to_decimal(b)
        return da is not None and db is not None and da == db
    if isinstance(a, list) or isinstance(b, list):
        if not (isinstance(a, list) and isinstance(b, list)):
            return False
        if len(a) != len(b):
            return False
        return all(json_equal_strict(x, y) for x, y in zip(a, b))
    if isinstance(a, dict) or isinstance(b, dict):
        if not (isinstance(a, dict) and isinstance(b, dict)):
            return False
        if a.keys() != b.keys():
            return False
        return all(json_equal_strict(a[k], b[k]) for k in a)
    return False


def explain_json_diff(a: Any, b: Any, path: str = "$") -> str:
    if type(a) is bool or type(b) is bool:
        if not (type(a) is bool and type(b) is bool and a is b):
            return (
                f"{path}: bool/type mismatch: {a!r} ({type(a).__name__}) "
                f"!= {b!r} ({type(b).__name__})"
            )
        return ""
    if a is None or b is None:
        if a is not b:
            return f"{path}: null/type mismatch: {a!r} != {b!r}"
        return ""
    if isinstance(a, str) or isinstance(b, str):
        if not (isinstance(a, str) and isinstance(b, str) and a == b):
            return f"{path}: string mismatch: {a!r} != {b!r}"
        return ""
    if _is_json_number(a) or _is_json_number(b):
        if not (_is_json_number(a) and _is_json_number(b)):
            return (
                f"{path}: type mismatch: {a!r} ({type(a).__name__}) "
                f"!= {b!r} ({type(b).__name__})"
            )
        da = _to_decimal(a)
        db = _to_decimal(b)
        if da is None or db is None:
            return f"{path}: non-finite number: {a!r} vs {b!r}"
        if da != db:
            return f"{path}: number mismatch: {da} != {db}"
        return ""
    if isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            return f"{path}: list length mismatch: {len(a)} != {len(b)}"
        for i, (x, y) in enumerate(zip(a, b)):
            d = explain_json_diff(x, y, f"{path}[{i}]")
            if d:
                return d
        return ""
    if isinstance(a, dict) and isinstance(b, dict):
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


# ---------------------------------------------------------------------------
# Process execution and outcome classification
# ---------------------------------------------------------------------------


@dataclass
class CmdResult:
    cmd: list[str]
    returncode: int
    stdout: str
    stderr: str
    timed_out: bool = False
    decode_error: str | None = None


@dataclass
class DiagnosticEntry:
    path: str | None
    kind: str
    line: str = ""


@dataclass
class DiagnosticInfo:
    kind: str
    paths: tuple[str, ...] = ()
    raw: str = ""
    entries: tuple[DiagnosticEntry, ...] = ()


@dataclass
class ToolOutcome:
    status: str
    returncode: int | None = None
    json_value: Any = None
    detail: str = ""
    stdout: str = ""
    stderr: str = ""
    diagnostic: DiagnosticInfo | None = None


@dataclass
class CaseOutcome:
    id: str
    family: str
    category: str
    detail: str
    official: ToolOutcome
    cuesmith: ToolOutcome
    case: dict[str, Any] = field(default_factory=dict)
    elapsed_seconds: float = 0.0
    shrink_steps: int = 0
    minimized_files: dict[str, str] | None = None
    shrink_revalidated: bool = False


def _decode_stream_strict(raw: bytes | None, label: str) -> tuple[str, str | None]:
    if not raw:
        return "", None
    try:
        return raw.decode("utf-8", errors="strict"), None
    except UnicodeDecodeError as exc:
        return (
            raw.decode("utf-8", errors="replace"),
            f"invalid UTF-8 on {label}: {exc}",
        )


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
    except subprocess.TimeoutExpired as exc:
        raw_out = (
            exc.stdout
            if isinstance(exc.stdout, bytes)
            else (exc.stdout.encode("utf-8", errors="replace") if isinstance(exc.stdout, str) else b"")
        )
        raw_err = (
            exc.stderr
            if isinstance(exc.stderr, bytes)
            else (exc.stderr.encode("utf-8", errors="replace") if isinstance(exc.stderr, str) else b"")
        )
        out, out_err = _decode_stream_strict(raw_out, "stdout")
        err, err_err = _decode_stream_strict(raw_err, "stderr")
        return CmdResult(
            cmd=cmd,
            returncode=-999,
            stdout=out,
            stderr=err,
            timed_out=True,
            decode_error=out_err or err_err,
        )
    out, out_err = _decode_stream_strict(proc.stdout, "stdout")
    err, err_err = _decode_stream_strict(proc.stderr, "stderr")
    return CmdResult(
        cmd=cmd,
        returncode=proc.returncode,
        stdout=out,
        stderr=err,
        decode_error=out_err or err_err,
    )


def looks_like_usage_or_io_error(stderr: str) -> str | None:
    low = stderr.lower()
    for marker in USAGE_IO_MARKERS:
        if marker in low:
            return marker
    return None


RUNTIME_FAULT_MARKERS = (
    "panic:",
    "traceback (most recent call last)",
    "internal error",
    "runtime fault",
    "runtime error",
    "segmentation fault",
    "goroutine ",
    "stack overflow",
    "fatal error:",
)

_PATH_SEG = r'(?:[A-Za-z_#][A-Za-z0-9_#]*(?:\[\])?|"[^"]*"|\d+)'
_DIAG_PATH_RE = re.compile(r'^(' + _PATH_SEG + r'(?:\.' + _PATH_SEG + r')*)\s*:\s+')
_FILE_PREFIX_RE = re.compile(r'^(?:[A-Za-z]:)?[^:\n]*\.cue:\s*')


def _classify_diagnostic_kind(text: str) -> str:
    low = text.lower()
    if (
        "cycle error" in low
        or "cyclic reference" in low
        or "structural cycle" in low
    ):
        return DIAG_CYCLE
    if (
        ("reference" in low and ("not found" in low or "undefined" in low))
        or "undefined reference" in low
        or "reference not found" in low
    ):
        return DIAG_UNDEFINED
    if (
        "resource limit" in low
        or "exceeds limit" in low
        or "limit exceeded" in low
        or "max_eval_steps" in low
        or ("output bytes" in low and "exceed" in low)
    ):
        return DIAG_RESOURCE
    if (
        re.search(r"(syntax error|parse error|unexpected token|illegal character|unterminated)", low)
        or re.search(r"(?m)^expected .*found", low)
        or "missing ',' in struct literal" in low
    ):
        return DIAG_SYNTAX
    if (
        "conflicting values" in low
        or "conflicting types" in low
        or "mismatched types" in low
        or "empty disjunction" in low
        or "field not allowed" in low
        or "not allowed in closed struct" in low
        or "cannot apply" in low
        or "invalid operation" in low
    ):
        return DIAG_CONFLICT
    if (
        "incomplete value" in low
        or "non-concrete" in low
        or "unresolved disjunction" in low
        or "not concrete" in low
    ):
        return DIAG_INCOMPLETE
    if (
        "unreferenced alias or let clause" in low
        or "cannot have both alias and field" in low
    ):
        return DIAG_STATIC
    return DIAG_UNKNOWN


def _parse_diagnostic_entries(stderr: str) -> tuple[DiagnosticEntry, ...]:
    entries: list[DiagnosticEntry] = []
    for raw_line in stderr.splitlines():
        if not raw_line.strip():
            continue
        if raw_line[0].isspace():
            # Indented rows are source-location or continuation lines of the
            # preceding diagnostic header; keep their text in raw stderr.
            continue
        line = _FILE_PREFIX_RE.sub("", raw_line.strip(), count=1)
        m = _DIAG_PATH_RE.match(line)
        if m:
            path = m.group(1)
            message = line[m.end():].strip() or line
            entries.append(
                DiagnosticEntry(
                    path=path,
                    kind=_classify_diagnostic_kind(message),
                    line=line,
                )
            )
            continue
        kind = _classify_diagnostic_kind(line)
        if kind != DIAG_UNKNOWN:
            entries.append(DiagnosticEntry(path=None, kind=kind, line=line))
    if not entries and stderr.strip():
        entries.append(
            DiagnosticEntry(
                path=None,
                kind=_classify_diagnostic_kind(stderr),
                line=stderr.strip(),
            )
        )
    return tuple(entries)


def extract_diagnostic_paths(stderr: str) -> tuple[str, ...]:
    paths: list[str] = []
    for entry in _parse_diagnostic_entries(stderr):
        if entry.path and entry.path not in paths:
            paths.append(entry.path)
    return tuple(paths)


def diagnostic_kind_signature(diagnostic: DiagnosticInfo | None) -> tuple[str, ...]:
    if diagnostic is None:
        return (DIAG_UNKNOWN,)
    if diagnostic.entries:
        return tuple(sorted({e.kind for e in diagnostic.entries}))
    return (diagnostic.kind,)


def classify_diagnostic(stderr: str) -> DiagnosticInfo:
    entries = _parse_diagnostic_entries(stderr)
    paths: list[str] = []
    for entry in entries:
        if entry.path and entry.path not in paths:
            paths.append(entry.path)
    if entries:
        kinds = {e.kind for e in entries}
        kind = entries[0].kind if len(kinds) > 1 else next(iter(kinds))
    else:
        kind = DIAG_UNKNOWN
    return DiagnosticInfo(
        kind=kind,
        paths=tuple(paths),
        raw=stderr,
        entries=entries,
    )


def _looks_like_runtime_fault(stderr: str) -> str | None:
    low = stderr.lower()
    for marker in RUNTIME_FAULT_MARKERS:
        if marker in low:
            return marker
    return None


def classify_tool_result(res: CmdResult) -> ToolOutcome:
    if res.timed_out:
        return ToolOutcome(
            status=CAT_TIMEOUT,
            returncode=res.returncode,
            detail="timed out",
            stdout=res.stdout,
            stderr=res.stderr,
        )
    if res.decode_error is not None:
        return ToolOutcome(
            status=CAT_RUNTIME_FAULT,
            returncode=res.returncode,
            detail=res.decode_error,
            stdout=res.stdout,
            stderr=res.stderr,
        )
    rc = res.returncode
    if rc < 0 or rc > 2:
        return ToolOutcome(
            status=CAT_CRASH,
            returncode=rc,
            detail=f"abnormal exit code {rc}",
            stdout=res.stdout,
            stderr=res.stderr,
        )
    if rc == 0:
        try:
            value = parse_json_strict(res.stdout)
        except (ValueError, StrictJsonError) as exc:
            return ToolOutcome(
                status=CAT_RUNTIME_FAULT,
                returncode=rc,
                detail=f"invalid JSON stdout: {exc}",
                stdout=res.stdout,
                stderr=res.stderr,
            )
        return ToolOutcome(
            status="success",
            returncode=rc,
            json_value=value,
            stdout=res.stdout,
            stderr=res.stderr,
        )
    # Non-zero (1 or 2): empty stderr and runtime-fault markers are never
    # reliable language-semantic rejection evidence.
    rt_marker = _looks_like_runtime_fault(res.stderr)
    if rt_marker is not None:
        return ToolOutcome(
            status=CAT_RUNTIME_FAULT,
            returncode=rc,
            detail=f"runtime fault marker {rt_marker!r}",
            stdout=res.stdout,
            stderr=res.stderr,
        )
    if rc == 2:
        return ToolOutcome(
            status=CAT_HOST_IO,
            returncode=rc,
            detail="exit code 2 (usage/host I/O)",
            stdout=res.stdout,
            stderr=res.stderr,
        )
    if not res.stderr.strip():
        return ToolOutcome(
            status=CAT_RUNTIME_FAULT,
            returncode=rc,
            detail=f"exit code {rc} with empty stderr",
            stdout=res.stdout,
            stderr=res.stderr,
        )
    marker = looks_like_usage_or_io_error(res.stderr)
    if marker is not None:
        return ToolOutcome(
            status=CAT_HOST_IO,
            returncode=rc,
            detail=f"usage/IO error marker {marker!r}",
            stdout=res.stdout,
            stderr=res.stderr,
        )
    diagnostic = classify_diagnostic(res.stderr)
    if diagnostic.kind == DIAG_UNKNOWN:
        return ToolOutcome(
            status=CAT_UNKNOWN_REJECT,
            returncode=rc,
            detail="unrecognized exit-1 stderr; quarantine as UnknownReject",
            stdout=res.stdout,
            stderr=res.stderr,
            diagnostic=diagnostic,
        )
    return ToolOutcome(
        status="semantic_reject",
        returncode=rc,
        detail=f"semantic rejection ({diagnostic.kind})",
        stdout=res.stdout,
        stderr=res.stderr,
        diagnostic=diagnostic,
    )


def classify_pair(official: ToolOutcome, cuesmith: ToolOutcome) -> tuple[str, str]:
    """Classify the pair of outcomes.  Both-reject is never counted as a match."""
    if official.status == "success" and cuesmith.status == "success":
        if json_equal_strict(official.json_value, cuesmith.json_value):
            return CAT_MATCH, "strict JSON match"
        return CAT_SILENT, explain_json_diff(cuesmith.json_value, official.json_value)
    if official.status == "success" and cuesmith.status == "semantic_reject":
        return CAT_WRONG_REJECT, "official accepted, cuesmith rejected"
    if official.status == "semantic_reject" and cuesmith.status == "success":
        return CAT_WRONG_ACCEPT, "official rejected, cuesmith accepted"
    if official.status == "semantic_reject" and cuesmith.status == "semantic_reject":
        ok_sig = diagnostic_kind_signature(official.diagnostic)
        ck_sig = diagnostic_kind_signature(cuesmith.diagnostic)
        if ok_sig != ck_sig:
            return (
                CAT_DIAGNOSTIC_MISMATCH,
                "both rejected but diagnostic kind differs: "
                f"official={list(ok_sig)}, cuesmith={list(ck_sig)}",
            )
        return CAT_BOTH_REJECT, "both rejected semantically; excluded from semantic matches"
    if official.status != "success" and official.status != "semantic_reject":
        return official.status, f"official tool status={official.status}: {official.detail}"
    return cuesmith.status, f"cuesmith tool status={cuesmith.status}: {cuesmith.detail}"


_WINDOWS_RESERVED_NAMES = frozenset(
    {
        "con",
        "prn",
        "aux",
        "nul",
        *(f"com{i}" for i in range(1, 10)),
        *(f"lpt{i}" for i in range(1, 10)),
    }
)


def _normalize_case_rel_path(rel: Any, *, allow_dot: bool = False) -> str:
    if not isinstance(rel, str) or not rel:
        raise ValueError(f"unsafe empty/non-string case path: {rel!r}")
    if "\x00" in rel or "\n" in rel or "\r" in rel:
        raise ValueError(f"unsafe control character in case path: {rel!r}")
    if rel.startswith("-"):
        raise ValueError(f"option-like case path not allowed: {rel!r}")
    if rel.startswith("/") or rel.startswith("\\") or "\\" in rel:
        raise ValueError(f"absolute/backslash/UNC case path not allowed: {rel!r}")
    if ":" in rel:
        raise ValueError(f"drive/colon/ADS case path not allowed: {rel!r}")
    if rel == ".":
        if allow_dot:
            return "."
        raise ValueError("'.' is only allowed as a package_dir input")
    if rel.startswith("./") or rel.endswith("/") or "//" in rel:
        raise ValueError(f"non-canonical case path not allowed: {rel!r}")
    parts = rel.split("/")
    for part in parts:
        if part in ("", ".", ".."):
            raise ValueError(f"unsafe path segment in {rel!r}")
        if part != part.rstrip(" ."):
            raise ValueError(f"Windows-ambiguous trailing dot/space in case path: {rel!r}")
        if any(ord(ch) < 32 for ch in part):
            raise ValueError(f"control character in case path: {rel!r}")
        if part.split(".")[0].lower() in _WINDOWS_RESERVED_NAMES:
            raise ValueError(f"reserved Windows device name in case path: {rel!r}")
    return rel


def _is_within(child: Path, root: Path) -> bool:
    try:
        child.resolve().relative_to(root.resolve())
        return True
    except ValueError:
        return False


def _write_case_files(root: Path, files: dict[str, str]) -> None:
    seen: dict[str, str] = {}
    for raw_rel, text in files.items():
        if not isinstance(raw_rel, str) or not isinstance(text, str):
            raise ValueError("case files must map strings to strings")
        rel = _normalize_case_rel_path(raw_rel)
        key = rel.casefold()
        if key in seen:
            raise ValueError(
                f"duplicate/normalized-colliding case file path: {raw_rel!r} vs {seen[key]!r}"
            )
        seen[key] = rel
        target = root.joinpath(*rel.split("/"))
        if not _is_within(target, root):
            raise ValueError(f"case file escapes temporary root: {raw_rel!r}")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")


def _looks_like_dir_input(raw: Any, files: dict[str, str]) -> bool:
    if not isinstance(raw, str) or not raw:
        return False
    if raw == ".":
        return True
    try:
        norm = _normalize_case_rel_path(raw)
    except ValueError:
        return False
    if norm in files:
        return False
    prefix = norm + "/"
    return any(k.startswith(prefix) for k in files)


def _case_input_spec(case: dict[str, Any]) -> tuple[str, list[str]]:
    raw_files = case.get("files")
    if not isinstance(raw_files, dict) or not raw_files:
        raise ValueError("case has no files mapping")
    files: dict[str, str] = {}
    for k in raw_files:
        nk = _normalize_case_rel_path(k)
        files[nk] = str(raw_files[k])
    cue_files = sorted(k for k in files if k.endswith(".cue"))
    mode = case.get("mode")
    if mode is not None and mode not in ("single", "multi_file", "package_dir"):
        raise ValueError(f"invalid case mode: {mode!r}")
    raw_inputs = case.get("inputs")
    if mode is None:
        if raw_inputs is None:
            if len(cue_files) != 1:
                raise ValueError(
                    "multiple/no .cue files require explicit mode+inputs (ambiguous case rejected)"
                )
            mode = "single"
        else:
            if not isinstance(raw_inputs, list) or not raw_inputs:
                raise ValueError("inputs must be a non-empty list")
            if len(raw_inputs) == 1 and _looks_like_dir_input(raw_inputs[0], files):
                mode = "package_dir"
            else:
                mode = "multi_file"

    if mode == "single":
        if len(cue_files) != 1:
            raise ValueError("single mode requires exactly one .cue file")
        expected = cue_files[0]
        if raw_inputs is None:
            return mode, [expected]
        if not isinstance(raw_inputs, list) or len(raw_inputs) != 1:
            raise ValueError("single mode requires one explicit input")
        inp = _normalize_case_rel_path(raw_inputs[0])
        if inp != expected:
            raise ValueError(f"single mode input {inp!r} must equal {expected!r}")
        return mode, [expected]

    if mode == "multi_file":
        if not isinstance(raw_inputs, list) or not raw_inputs:
            raise ValueError("multi_file mode requires explicit non-empty inputs list")
        inputs: list[str] = []
        for raw in raw_inputs:
            inp = _normalize_case_rel_path(raw)
            if not inp.endswith(".cue"):
                raise ValueError(f"multi_file input must be a .cue file: {inp!r}")
            if inp not in files:
                raise ValueError(f"multi_file input not declared in files: {inp!r}")
            if inp in inputs:
                raise ValueError(f"duplicate multi_file input: {inp!r}")
            inputs.append(inp)
        if set(inputs) != set(cue_files):
            missing = sorted(set(cue_files) - set(inputs))
            raise ValueError(
                "multi_file inputs must explicitly include every .cue file; omitted=" + repr(missing)
            )
        return mode, inputs

    # package_dir
    if not isinstance(raw_inputs, list) or len(raw_inputs) != 1:
        raise ValueError("package_dir mode requires exactly one directory input")
    raw_dir = raw_inputs[0]
    if not isinstance(raw_dir, str):
        raise ValueError("package_dir input must be a string")
    if raw_dir == ".":
        return mode, ["."]
    norm = _normalize_case_rel_path(raw_dir)
    if norm in files:
        raise ValueError(f"package_dir input is a file, not a directory: {norm!r}")
    prefix = norm + "/"
    if not any(k.startswith(prefix) for k in files):
        raise ValueError(f"package_dir input directory has no declared files: {norm!r}")
    return mode, [norm]


def _case_inputs(case: dict[str, Any]) -> list[str]:
    return _case_input_spec(case)[1]


def evaluate_case(
    case: dict[str, Any],
    *,
    cue_bin: str,
    cuesmith_bin: str,
    timeout: float,
) -> CaseOutcome:
    cid = str(case.get("id", "<case>"))
    family = str(case.get("family", "fixed"))
    files = case.get("files")
    if not isinstance(files, dict) or not files:
        raise ValueError(f"case {cid}: missing non-empty files mapping")
    t0 = time.monotonic()
    with tempfile.TemporaryDirectory(prefix="cuesmith-rdiff-") as tmp:
        root = Path(tmp)
        _write_case_files(root, {str(k): str(v) for k, v in files.items()})
        mode, inputs = _case_input_spec(case)
        for inp in inputs:
            if inp == ".":
                continue
            p = root.joinpath(*inp.split("/"))
            if not _is_within(p, root):
                raise ValueError(f"input escapes temporary root: {inp!r}")
            if mode == "package_dir":
                if not p.is_dir():
                    raise ValueError(f"missing package_dir input directory: {inp!r}")
            elif not p.is_file():
                raise ValueError(f"missing input file: {inp!r}")
        cli_inputs = [
            (
                "." if inp == "." else f"./{inp}"
                if mode == "package_dir"
                else inp
            )
            for inp in inputs
        ]
        official_res = run_tool(
            [cue_bin, "export", "--out", "json", *cli_inputs],
            cwd=root,
            timeout=timeout,
        )
        cuesmith_res = run_tool(
            [cuesmith_bin, "export", "--out", "json", *cli_inputs],
            cwd=root,
            timeout=timeout,
        )
    official = classify_tool_result(official_res)
    cuesmith = classify_tool_result(cuesmith_res)
    category, detail = classify_pair(official, cuesmith)
    return CaseOutcome(
        id=cid,
        family=family,
        category=category,
        detail=detail,
        official=official,
        cuesmith=cuesmith,
        case=case,
        elapsed_seconds=time.monotonic() - t0,
    )


# ---------------------------------------------------------------------------
# Recursive batch splitting / isolation
# ---------------------------------------------------------------------------


def case_id(case: dict[str, Any]) -> str:
    return str(case.get("id", "<case>"))


def synthetic_failure(case: dict[str, Any], detail: str) -> CaseOutcome:
    cid = case_id(case)
    return CaseOutcome(
        id=cid,
        family=str(case.get("family", "unknown")),
        category=CAT_RUNTIME_FAULT,
        detail=detail,
        official=ToolOutcome(status=CAT_RUNTIME_FAULT, detail=detail),
        cuesmith=ToolOutcome(status=CAT_RUNTIME_FAULT, detail=detail),
        case=case,
    )


def evaluate_batch_threadsafe(
    batch: Sequence[dict[str, Any]],
    *,
    cue_bin: str,
    cuesmith_bin: str,
    timeout: float,
) -> list[CaseOutcome]:
    # Each case owns an isolated subprocess pair and temporary directory.  A
    # per-case exception becomes an explicit runtime_fault outcome immediately,
    # preserving all previously completed results in this batch.
    results: list[CaseOutcome] = []
    for case in batch:
        try:
            outcome = evaluate_case(
                case,
                cue_bin=cue_bin,
                cuesmith_bin=cuesmith_bin,
                timeout=timeout,
            )
        except Exception as exc:
            outcome = synthetic_failure(
                case, f"harness case exception: {type(exc).__name__}: {exc}"
            )
        results.append(outcome)
    return results


def outcome_fingerprint(out: CaseOutcome) -> str:
    if out.category == CAT_SILENT:
        return f"{out.category}|{out.detail.split(':', 1)[0]}"
    if out.category in (CAT_WRONG_ACCEPT, CAT_WRONG_REJECT, CAT_BOTH_REJECT, CAT_DIAGNOSTIC_MISMATCH):
        ok = out.official.diagnostic.kind if out.official.diagnostic else out.official.status
        ck = out.cuesmith.diagnostic.kind if out.cuesmith.diagnostic else out.cuesmith.status
        return f"{out.category}|{ok}|{ck}"
    return out.category


def run_batches_recursive(
    cases: Sequence[dict[str, Any]],
    evaluate_batch: Callable[[Sequence[dict[str, Any]]], list[CaseOutcome]],
    *,
    batch_size: int = 64,
    max_depth: int = 16,
) -> tuple[list[CaseOutcome], list[dict[str, Any]], dict[str, int]]:
    """Run cases in batches, preserving the first complete result per case.

    Recursive splitting is used only to locate missing results or batch-level
    harness exceptions/protocol mismatches.  A valid per-case timeout, crash,
    silent mismatch, etc. is preserved as the first outcome and never re-run
    merely because the batch contains another failure.  If a case must be
    executed again to locate a missing/mismatched result and the repeat differs
    from its first result, it is reported as ``flaky`` and fails the run.
    """
    results_by_id: dict[str, CaseOutcome] = {}
    result_order: list[str] = []
    split_log: list[dict[str, Any]] = []
    exec_stats = {
        "batches_evaluated": 0,
        "case_attempts": 0,
        "retries": 0,
        "flaky": 0,
        "protocol_errors": 0,
    }

    def make_flaky(first: CaseOutcome, repeat: CaseOutcome) -> CaseOutcome:
        detail = (
            "nondeterministic re-execution: first="
            f"{outcome_fingerprint(first)!r} repeat={outcome_fingerprint(repeat)!r}"
        )
        return CaseOutcome(
            id=first.id,
            family=first.family,
            category=CAT_FLAKY,
            detail=detail,
            official=first.official,
            cuesmith=first.cuesmith,
            case=first.case,
            elapsed_seconds=first.elapsed_seconds + repeat.elapsed_seconds,
        )

    def record(case: dict[str, Any], out: CaseOutcome) -> None:
        cid = case_id(case)
        if out.id != cid:
            exec_stats["protocol_errors"] += 1
            split_log.append(
                {"event": "id_mismatch_record", "expected_id": cid, "got_id": out.id}
            )
            out = synthetic_failure(
                case, f"outcome id {out.id!r} does not match input id {cid!r}"
            )
        if cid in results_by_id:
            first = results_by_id[cid]
            exec_stats["retries"] += 1
            if outcome_fingerprint(first) != outcome_fingerprint(out):
                exec_stats["flaky"] += 1
                flaky = make_flaky(first, out)
                # Keep original position in result order.
                for i, existing_id in enumerate(result_order):
                    if existing_id == cid:
                        result_order[i] = cid
                        break
                results_by_id[cid] = flaky
            return
        results_by_id[cid] = out
        result_order.append(cid)

    def process(batch: Sequence[dict[str, Any]], depth: int) -> None:
        if not batch:
            return
        ids = [case_id(c) for c in batch]
        expected_by_id = {case_id(c): c for c in batch}
        if len(expected_by_id) != len(batch):
            exec_stats["protocol_errors"] += 1
            split_log.append({"event": "duplicate_input_ids", "depth": depth, "ids": ids})
        exec_stats["batches_evaluated"] += 1
        exec_stats["case_attempts"] += len(batch)
        try:
            outcomes = evaluate_batch(batch)
        except Exception as exc:  # batch-level harness exception
            if len(batch) <= 1 or depth >= max_depth:
                split_log.append(
                    {
                        "event": "singleton_error" if len(batch) <= 1 else "max_depth_error",
                        "ids": ids,
                        "error": str(exc),
                    }
                )
                for case in batch:
                    record(case, synthetic_failure(case, f"harness batch exception: {exc}"))
                return
            split_log.append(
                {"event": "split_exception", "depth": depth, "ids": ids, "error": str(exc)}
            )
            mid = len(batch) // 2
            process(batch[:mid], depth + 1)
            process(batch[mid:], depth + 1)
            return

        matched: dict[str, CaseOutcome] = {}
        flaky_by_id: dict[str, CaseOutcome] = {}
        extra_ids: list[str] = []
        duplicate_outcome_ids: list[str] = []
        if not isinstance(outcomes, list):
            exec_stats["protocol_errors"] += 1
            split_log.append(
                {"event": "non_list_outcomes", "depth": depth, "ids": ids, "type": type(outcomes).__name__}
            )
            outcomes = []
        for out in outcomes:
            if not isinstance(out, CaseOutcome):
                exec_stats["protocol_errors"] += 1
                extra_ids.append(f"<non-CaseOutcome:{type(out).__name__}>")
                continue
            if out.id not in expected_by_id:
                exec_stats["protocol_errors"] += 1
                extra_ids.append(out.id)
                continue
            if out.id in matched:
                exec_stats["protocol_errors"] += 1
                duplicate_outcome_ids.append(out.id)
                if outcome_fingerprint(matched[out.id]) != outcome_fingerprint(out):
                    exec_stats["flaky"] += 1
                    flaky_by_id[out.id] = make_flaky(matched[out.id], out)
                continue
            matched[out.id] = out

        # Preserve every valid first result immediately.
        for cid in ids:
            if cid in matched:
                record(expected_by_id[cid], flaky_by_id.get(cid, matched[cid]))

        missing = [expected_by_id[cid] for cid in ids if cid not in matched]
        if extra_ids or duplicate_outcome_ids or len(matched) + len(extra_ids) != len(batch) and not missing:
            exec_stats["protocol_errors"] += 1
            split_log.append(
                {
                    "event": "outcome_id_set_mismatch",
                    "depth": depth,
                    "input_ids": ids,
                    "matched_ids": list(matched.keys()),
                    "extra_ids": extra_ids,
                    "duplicate_ids": duplicate_outcome_ids,
                }
            )
        if not missing:
            return
        if len(missing) < len(batch) and len(missing) == 1:
            process(missing, depth + 1)
            return
        if len(batch) > 1 and depth < max_depth:
            split_log.append(
                {
                    "event": "split_missing_results",
                    "depth": depth,
                    "missing_ids": [case_id(c) for c in missing],
                }
            )
            mid = len(missing) // 2
            if mid == 0:
                process(missing, depth + 1)
            else:
                process(missing[:mid], depth + 1)
                process(missing[mid:], depth + 1)
            return
        for case in missing:
            if depth >= max_depth:
                record(
                    case,
                    synthetic_failure(
                        case, "missing batch outcome after max recursive depth"
                    ),
                )
            else:
                process([case], depth + 1)

    for start in range(0, len(cases), max(1, batch_size)):
        process(cases[start : start + max(1, batch_size)], 0)
    # Guarantee one-to-one coverage; never drop a case.
    for case in cases:
        cid = case_id(case)
        if cid not in results_by_id:
            record(case, synthetic_failure(case, "case produced no outcome"))
    results = [results_by_id[cid] for cid in result_order]
    return results, split_log, exec_stats


# ---------------------------------------------------------------------------
# Automatic failure shrinking (line-based ddmin preserving category)
# ---------------------------------------------------------------------------


@dataclass
class ShrinkResult:
    files: dict[str, str]
    steps: int
    changed: bool


def shrink_case(
    case: dict[str, Any],
    original_category: str,
    evaluate_src: Callable[[str], CaseOutcome],
    *,
    max_steps: int = 120,
    original_fingerprint: str | None = None,
) -> ShrinkResult:
    """Greedy line/chunk deletion preserving category and failure fingerprint.

    The category must remain identical (e.g. silent_mismatch, wrong_accept,
    wrong_reject, timeout, crash, runtime_fault); when a fingerprint is given
    (for example the differing JSON path), candidates must preserve it too.
    """
    files = {str(k): str(v) for k, v in (case.get("files") or {}).items()}
    target_name = "main.cue" if "main.cue" in files else next(
        (k for k in sorted(files) if k.endswith(".cue")), None
    )
    if target_name is None or max_steps <= 0:
        return ShrinkResult(files=files, steps=0, changed=False)
    original = files[target_name]
    best = original
    steps = 0
    cache: dict[str, bool] = {original: True}

    def accepts(candidate: str) -> bool:
        nonlocal steps
        if not candidate.strip() or candidate == best:
            return False
        if candidate in cache:
            return cache[candidate]
        if steps >= max_steps:
            return False
        steps += 1
        try:
            out = evaluate_src(candidate)
        except Exception:
            cache[candidate] = False
            return False
        ok = out.category == original_category
        if ok and original_fingerprint is not None:
            ok = outcome_fingerprint(out) == original_fingerprint
        cache[candidate] = ok
        return ok

    # 1. Drop trailing/extra blank lines and normalize CRLF.
    normalized = best.replace("\r\n", "\n").replace("\r", "\n")
    if accepts(normalized):
        best = normalized

    # 2. Greedy single-line deletion until fixed point.
    while steps < max_steps:
        lines = best.split("\n")
        if len(lines) <= 1:
            break
        changed = False
        for i in range(len(lines)):
            candidate = "\n".join(lines[:i] + lines[i + 1 :]).strip("\n") + "\n"
            if accepts(candidate):
                best = candidate
                changed = True
                break
        if not changed:
            break

    # 3. Coarse chunk deletion (ddmin-style halves), then re-run line pass.
    chunk = max(2, len(best.split("\n")) // 2)
    while chunk >= 2 and steps < max_steps:
        lines = best.split("\n")
        if chunk >= len(lines):
            chunk //= 2
            continue
        changed = False
        for start in range(0, len(lines), chunk):
            if steps >= max_steps:
                break
            candidate_lines = lines[:start] + lines[start + chunk :]
            candidate = "\n".join(candidate_lines).strip("\n") + "\n"
            if accepts(candidate):
                best = candidate
                changed = True
                break
        if not changed:
            chunk //= 2

    while steps < max_steps:
        lines = best.split("\n")
        if len(lines) <= 1:
            break
        changed = False
        for i in range(len(lines)):
            candidate = "\n".join(lines[:i] + lines[i + 1 :]).strip("\n") + "\n"
            if accepts(candidate):
                best = candidate
                changed = True
                break
        if not changed:
            break

    # 4. Controlled literal simplification (line deletion cannot shrink one-line
    # structs); every candidate still must preserve category+fingerprint.
    for pattern, replacement in (
        (r"\b\d+(?:\.\d+)?\b", "1"),
        (r'"(?:\\.|[^"\\])*"', '"a"'),
    ):
        if steps >= max_steps:
            break
        matches = list(re.finditer(pattern, best))
        for m in reversed(matches):
            if steps >= max_steps:
                break
            candidate = best[: m.start()] + replacement + best[m.end() :]
            if accepts(candidate):
                best = candidate
                break

    if best != original:
        out_files = dict(files)
        out_files[target_name] = best
        return ShrinkResult(files=out_files, steps=steps, changed=True)
    return ShrinkResult(files=files, steps=steps, changed=False)


# ---------------------------------------------------------------------------
# Generators
# ---------------------------------------------------------------------------


@dataclass
class GeneratedCase:
    case: dict[str, Any]
    family: str
    signature: str
    seed: int = 0
    index: int = 0


def _rng_for(seed: int, index: int) -> random.Random:
    # Stable splitmix64-style mixing independent of Python hash randomization.
    x = (seed + 0x9E3779B97F4A7C15 * (index + 1)) & 0xFFFFFFFFFFFFFFFF
    x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9 & 0xFFFFFFFFFFFFFFFF
    x = (x ^ (x >> 27)) * 0x94D049BB133111EB & 0xFFFFFFFFFFFFFFFF
    x ^= x >> 31
    return random.Random(x)


def _pick(rng: random.Random, items: Sequence[Any]) -> Any:
    return items[rng.randrange(len(items))]


def _case(
    cid: str,
    family: str,
    source: str,
    *,
    files: dict[str, str] | None = None,
    inputs: list[str] | None = None,
    mode: str | None = None,
    signature: str | None = None,
) -> GeneratedCase:
    file_map = files if files is not None else {"main.cue": source}
    case: dict[str, Any] = {"id": cid, "family": family, "files": file_map}
    if inputs is not None:
        case["inputs"] = inputs
    if mode is not None:
        case["mode"] = mode
    if signature is None:
        # Generator-provided structure label: drop only the numeric sequence
        # index, leaving family + mode tags (not a literal-dependent regex).
        signature = re.sub(r"_\d+(?=_|$)", "", cid)
    return GeneratedCase(case=case, family=family, signature=signature)


def _gen_default_dep(rng: random.Random, index: int) -> GeneratedCase:
    kind = _pick(rng, ("int_ref", "int_arith", "int_list", "int_nested", "int_chain", "int_mul", "string_ref", "string_interp", "bool_ref"))
    n = rng.randint(2, 99)
    if kind == "int_ref":
        src = f"#D: {{\n  x: *1 | int\n  y: x\n}}\nu: #D & {{x: {n}}}\n"
    elif kind == "int_arith":
        src = f"#D: {{\n  x: *1 | int\n  y: x + 1\n}}\nu: #D & {{x: {n}, y: {n + 1}}}\n"
    elif kind == "int_list":
        src = f"#D: {{\n  x: *1 | int\n  y: [x, x + 1]\n}}\nu: #D & {{x: {n}}}\n"
    elif kind == "int_nested":
        src = f"#D: {{\n  x: *1 | int\n  inner: {{y: x}}\n}}\nu: #D & {{x: {n}}}\n"
    elif kind == "int_chain":
        src = f"#D: {{\n  x: *1 | int\n  z: x\n  y: z + 1\n}}\nu: #D & {{x: {n}}}\n"
    elif kind == "int_mul":
        src = f"#D: {{\n  x: *1 | int\n  y: x * 2\n}}\nu: #D & {{x: {n}}}\n"
    elif kind == "string_ref":
        s = _pick(rng, ("b", "hello", "x"))
        src = f'#D: {{\n  x: *"a" | string\n  y: x\n}}\nu: #D & {{x: "{s}"}}\n'
    elif kind == "string_interp":
        s = _pick(rng, ("b", "hello", "x"))
        src = '#D: {\n  x: *"a" | string\n  y: "v=\\(x)"\n}\nu: #D & {x: "' + s + '"}\n'
    else:
        src = "#D: {\n  x: *false | bool\n  y: x\n}\nu: #D & {x: true}\n"
    return _case(f"default_dep_{index}_{kind}", "default_dep", src)


def _gen_multi_instance(rng: random.Random, index: int) -> GeneratedCase:
    a = rng.randint(2, 50)
    b = rng.randint(51, 99)
    src = (
        f"#D: {{\n  x: *1 | int\n  y: x\n}}\n"
        f"u: #D\nv: #D & {{x: {a}}}\nw: #D & {{x: {b}}}\n"
    )
    return _case(f"multi_instance_{index}", "multi_instance", src)


def _gen_repeated_decl(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 99)
    mode = _pick(rng, ("separate", "swap", "triple", "inline"))
    if mode == "separate":
        src = f"u: {{\n  x: *1 | int\n  y: x\n}}\nu: {{\n  x: {n}\n}}\n"
    elif mode == "swap":
        src = f"u: {{\n  x: {n}\n}}\nu: {{\n  x: *1 | int\n  y: x\n}}\n"
    elif mode == "triple":
        src = f"u: {{\n  x: *1 | int\n  y: x\n}}\nu: {{}}\nu: {{x: {n}}}\n"
    else:
        src = f"u: {{\n  x: *1 | int\n  y: x\n}} & {{\n  x: {n}\n}}\n"
    return _case(f"repeated_decl_{index}_{mode}", "repeated_decl", src)


def _gen_if_cond(rng: random.Random, index: int) -> GeneratedCase:
    port = rng.choice((443, 8443, 9000))
    mode = _pick(rng, ("false_to_true", "false_to_true_extra", "true_to_false", "true_to_false_extra", "derived_cond"))
    if mode == "false_to_true":
        src = f"#D: {{\n  enabled: *false | bool\n  if enabled {{\n    port: {port}\n  }}\n}}\napp: #D & {{enabled: true}}\n"
    elif mode == "false_to_true_extra":
        src = f"#D: {{\n  enabled: *false | bool\n  if enabled {{\n    port: {port}\n  }}\n}}\napp: #D & {{enabled: true, port: {port + 1}}}\n"
    elif mode == "true_to_false":
        src = f"#D: {{\n  enabled: *true | bool\n  if enabled {{\n    port: {port}\n  }}\n}}\napp: #D & {{enabled: false}}\n"
    elif mode == "true_to_false_extra":
        src = f"#D: {{\n  enabled: *true | bool\n  if enabled {{\n    port: {port}\n  }}\n}}\napp: #D & {{enabled: false, port: {port + 1}}}\n"
    else:
        threshold = rng.randint(1, 5)
        src = f"#D: {{\n  x: *1 | int\n  if x > {threshold} {{\n    flag: true\n  }}\n}}\nu: #D & {{x: {threshold + 2}}}\n"
    return _case(f"if_cond_{index}_{mode}", "if_cond", src)


def _gen_if_order(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(1, 9)
    mode = _pick(rng, ("if_before_assign", "assign_before_if"))
    if mode == "if_before_assign":
        src = (
            f"u: {{\n  x: *1 | int\n  if x == 1 {{\n    y: 1\n  }}\n  if true {{\n    x: {n + 1}\n  }}\n}}\n"
        )
    else:
        src = (
            f"u: {{\n  x: *1 | int\n  if true {{\n    x: {n + 1}\n  }}\n  if x == 1 {{\n    y: 1\n  }}\n}}\n"
        )
    return _case(f"if_order_{index}_{mode}", "if_order", src)


def _gen_dynamic_label(rng: random.Random, index: int) -> GeneratedCase:
    a = _pick(rng, ("a", "alpha", "k"))
    b = _pick(rng, ("b", "beta", "z"))
    src = (
        f'#D: {{\n  name: *"{a}" | string\n  "\\(name)": {rng.randint(2, 9)}\n}}\n'
        f'u: #D & {{name: "{b}"}}\n'
    )
    return _case(f"dynamic_label_{index}", "dynamic_label", src)


def _gen_for_comp(rng: random.Random, index: int) -> GeneratedCase:
    k = rng.randint(2, 5)
    vals = ", ".join(str(k + j) for j in range(2))
    src = (
        f"#D: {{\n  xs: *[1] | [...int]\n  out: [for v in xs {{v * {k}}}]\n}}\n"
        f"u: #D & {{xs: [{vals}]}}\n"
    )
    return _case(f"for_comp_{index}", "for_comp", src)


def _gen_disjunction(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 10)
    mode = _pick(rng, ("branch_fold", "branch_fold_swap", "with_y_constraint", "default_struct"))
    if mode == "branch_fold":
        src = f"u: ({{x: *1 | int, y: x}} | {{x: *1 | int, y: *1 | int}}) & {{x: {n}}}\n"
    elif mode == "branch_fold_swap":
        src = f"u: ({{x: *1 | int, y: *1 | int}} | {{x: *1 | int, y: x}}) & {{x: {n}}}\n"
    elif mode == "with_y_constraint":
        src = f"u: ({{x: *1 | int, y: x}} | {{x: *1 | int, y: *1 | int}}) & {{x: {n}}} & {{y: {n}}}\n"
    else:
        src = f"#D: {{x: *1 | int | {n}}}\nu: #D & {{x: {n + 1}}}\n"
    return _case(f"disjunction_{index}_{mode}", "disjunction", src)


def _gen_pattern(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 9)
    mode = _pick(rng, ("pattern_x", "pattern_value"))
    if mode == "pattern_x":
        src = f'u: {{\n  x: *1 | int\n  y: x\n  [=~"^x$"]: {n}\n}}\n'
    else:
        src = f'u: {{\n  x: *1 | int\n  y: x\n  [=~"^y$"]: {n}\n}}\n'
    return _case(f"pattern_{index}_{mode}", "pattern", src)


def _gen_embed_quoted(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 9)
    mode = _pick(rng, ("quoted_shadow", "quoted_right_constraint", "inline_embed_outer", "embed_no_bind"))
    if mode == "quoted_shadow":
        src = f'u: {{\n  x: {n}\n  a: {{\n    "x": 1\n    y: x\n  }}\n}}\n'
    elif mode == "quoted_right_constraint":
        src = f'u: {{\n  x: *1 | int\n  y: x\n}} & {{\n  "x": {n}\n}}\n'
    elif mode == "inline_embed_outer":
        src = f"u: {{\n  x: {n}\n  y: x\n  {{\n    z: y\n  }}\n}}\n"
    else:
        src = "u: {\n  {x: 1}\n  y: x\n}\n"
    return _case(f"embed_quoted_{index}_{mode}", "embed_quoted", src)


def _gen_let_alias(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 9)
    mode = _pick(rng, ("let_add", "let_ref", "alias_ref"))
    if mode == "let_add":
        src = f"#D: {{\n  x: *1 | int\n  let k = x + 1\n  y: k\n}}\nu: #D & {{x: {n}}}\n"
    elif mode == "let_ref":
        src = f"#D: {{\n  x: *1 | int\n  let k = x\n  y: k\n}}\nu: #D & {{x: {n}}}\n"
    else:
        src = f"#D: {{\n  X = x: *1 | int\n  y: X\n}}\nu: #D & {{x: {n}}}\n"
    return _case(f"let_alias_{index}_{mode}", "let_alias", src)


def _gen_nested(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 9)
    mode = _pick(rng, ("nested_chain", "nested_shadow", "nested_list", "nested_external"))
    if mode == "nested_chain":
        src = f"#D: {{\n  x: *1 | int\n  inner: {{a: x}}\n  y: inner.a + 1\n}}\nu: #D & {{x: {n}}}\n"
    elif mode == "nested_shadow":
        src = f"#D: {{\n  x: *1 | int\n  inner: {{x: {n + 3}, y: x}}\n}}\nu: #D & {{x: {n}}}\n"
    elif mode == "nested_list":
        src = f"#D: {{\n  x: *1 | int\n  ys: [{{v: x}}, {{v: x + 1}}]\n}}\nu: #D & {{x: {n}}}\n"
    else:
        src = f"#D: {{\n  x: *1 | int\n  inner: {{a: x}}\n}}\nu: #D & {{x: {n}, inner: {{a: {n}}}}}\n"
    return _case(f"nested_{index}_{mode}", "nested", src)


def _gen_numeric_unicode(rng: random.Random, index: int) -> GeneratedCase:
    big = 9007199254740993 + rng.randint(0, 20)
    mode = _pick(rng, ("bigint", "decimal", "unicode", "unicode_label"))
    if mode == "bigint":
        src = f"#D: {{\n  x: *{big} | int\n  y: x + 1\n}}\nu: #D & {{x: {big + 2}}}\n"
    elif mode == "decimal":
        d = _pick(rng, ("1.50", "2.25", "0.10"))
        src = f"#D: {{\n  x: *{d} | number\n  y: x * 2\n}}\nu: #D & {{x: {d}}}\n"
    elif mode == "unicode":
        s = _pick(rng, ("é", "漢", "😀"))
        src = f'u: {{\n  x: *"{s}" | string\n  y: x + "!"\n}}\n'
    else:
        lab = _pick(rng, ("café", "字段", "λ"))
        src = f'u: {{\n  "{lab}": {rng.randint(1, 9)}\n  x: *1 | int\n}}\n'
    return _case(f"numeric_unicode_{index}_{mode}", "numeric_unicode", src)


def _gen_list_nested(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 9)
    mode = _pick(rng, ("list_unify", "list_default"))
    if mode == "list_unify":
        src = f"#D: {{\n  x: *1 | int\n  y: x\n}}\nxs: [#D] & [{{x: {n}}}]\n"
    else:
        src = f"#D: {{\n  x: *1 | int\n  ys: [{{v: x}}, {{v: x + 1}}]\n}}\nu: #D & {{x: {n}}}\n"
    return _case(f"list_nested_{index}_{mode}", "list_nested", src)


def _gen_optional_required(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 9)
    mode = _pick(rng, ("optional_absent", "optional_supplied", "hidden_dep"))
    if mode == "optional_absent":
        src = "#D: {\n  a?: int\n  b: *\"x\" | string\n  y: b\n}\nu: #D\n"
    elif mode == "optional_supplied":
        src = f"#D: {{\n  a?: int\n  b: *\"x\" | string\n}}\nu: #D & {{a: {n}}}\n"
    else:
        src = f"#D: {{\n  _h: *1 | int\n  x: _h + 1\n}}\nu: #D & {{x: {n + 1}}}\n"
    return _case(f"optional_required_{index}_{mode}", "optional_required", src)


def _gen_closure(rng: random.Random, index: int) -> GeneratedCase:
    n = rng.randint(2, 9)
    mode = _pick(rng, ("closed_ok", "closed_extra", "closed_override"))
    if mode == "closed_ok":
        src = f"#D: {{\n  x: *1 | int\n  y: x\n}}\nu: #D & {{x: {n}}}\n"
    elif mode == "closed_extra":
        src = f"#D: {{\n  x: *1 | int\n}}\nu: #D & {{x: {n}, z: 1}}\n"
    else:
        src = f"#D: {{\n  enabled: *false | bool\n  if enabled {{\n    port: {n}\n  }}\n}}\nu: #D & {{enabled: true}}\n"
    return _case(f"closure_{index}_{mode}", "closure", src)


_NAME_POOL = tuple("abcdefghijklmnopqrstuvwxyz") + tuple(f"n{i}" for i in range(20))
_STRING_POOL = ("alpha", "beta", "gamma", "delta", "x", "é", "漢")


def _fresh_name(rng: random.Random, used: set[str]) -> str | None:
    avail = [n for n in _NAME_POOL if n not in used]
    if not avail:
        return None
    name = _pick(rng, avail)
    used.add(name)
    return name


def _cue_str(s: str) -> str:
    return json.dumps(s, ensure_ascii=False)


def _int_expr(rng: random.Random, scope: Sequence[tuple[str, str]], tags: list[str]) -> str:
    ints = [n for n, t in scope if t == "int"]
    choices = ["lit"]
    if ints:
        choices += ["ref", "add", "mul"]
    op = _pick(rng, choices)
    if op == "lit":
        return str(rng.randint(0, 50))
    if op == "ref":
        tags.append("ref_int")
        return _pick(rng, ints)
    if op == "add":
        tags.append("add")
        return f"{_pick(rng, ints)} + {rng.randint(1, 9)}"
    tags.append("mul")
    return f"{_pick(rng, ints)} * {rng.randint(2, 5)}"


def _string_expr(rng: random.Random, scope: Sequence[tuple[str, str]], tags: list[str]) -> str:
    strings = [n for n, t in scope if t == "string"]
    choices = ["lit"]
    if strings:
        choices += ["ref", "concat", "interp"]
    op = _pick(rng, choices)
    if op == "lit":
        return _cue_str(_pick(rng, _STRING_POOL))
    if op == "ref":
        tags.append("ref_string")
        return _pick(rng, strings)
    if op == "concat":
        tags.append("concat")
        return f"{_pick(rng, strings)} + {_cue_str(_pick(rng, _STRING_POOL))}"
    tags.append("interp")
    return '"v=\\(' + _pick(rng, strings) + ')"'


def _bool_expr(rng: random.Random, scope: Sequence[tuple[str, str]], tags: list[str]) -> str:
    ints = [n for n, t in scope if t == "int"]
    bools = [n for n, t in scope if t == "bool"]
    choices = ["lit"]
    if ints:
        choices += ["cmp_gt", "cmp_eq", "cmp_ne"]
    if bools:
        choices.append("ref")
    op = _pick(rng, choices)
    if op == "lit":
        return _pick(rng, ("true", "false"))
    if op == "ref":
        tags.append("ref_bool")
        return _pick(rng, bools)
    tags.append(op)
    var = _pick(rng, ints)
    n = rng.randint(0, 12)
    if op == "cmp_gt":
        return f"{var} > {n}"
    if op == "cmp_eq":
        return f"{var} == {n}"
    return f"{var} != {n}"


def _list_expr(rng: random.Random, scope: Sequence[tuple[str, str]], tags: list[str]) -> str:
    tags.append("list")
    length = rng.randint(1, 3)
    elems = [_int_expr(rng, scope, tags) for _ in range(length)]
    return "[" + ", ".join(elems) + "]"


def _struct_expr(
    rng: random.Random,
    scope: Sequence[tuple[str, str]],
    tags: list[str],
    depth: int,
    used: set[str] | None = None,
) -> str:
    tags.append("nested_struct")
    fields: list[str] = []
    if used is None:
        used = set()
    count = rng.randint(1, 2)
    for _ in range(count):
        name = _fresh_name(rng, used)
        if name is None:
            break
        typ = _pick(rng, ("int", "string", "bool"))
        if typ == "int":
            val = _int_expr(rng, scope, tags)
        elif typ == "string":
            val = _string_expr(rng, scope, tags)
        else:
            val = _bool_expr(rng, scope, tags)
        fields.append(f"{name}: {val}")
    if not fields:
        fields.append(f"n{rng.randint(1000, 9999)}: {rng.randint(0, 9)}")
    return "{ " + ", ".join(fields) + " }"


def _expr_for_type(
    rng: random.Random,
    typ: str,
    scope: Sequence[tuple[str, str]],
    tags: list[str],
    used: set[str] | None = None,
) -> str:
    if typ == "int":
        return _int_expr(rng, scope, tags)
    if typ == "string":
        return _string_expr(rng, scope, tags)
    if typ == "bool":
        return _bool_expr(rng, scope, tags)
    if typ == "list":
        return _list_expr(rng, scope, tags)
    return _struct_expr(rng, scope, tags, 1, used)


def _base_field(
    rng: random.Random,
    typ: str,
    tags: list[str],
    used: set[str] | None = None,
) -> tuple[str, str | None, str | None]:
    """Return (declaration, override value, alternate override value).

    Every scalar/list declaration has a concrete default so a bare instance
    remains complete, while usage overrides still exercise constraint checking.
    """
    if typ == "int":
        mode = _pick(rng, ("default_int", "bounded_int", "plain_int", "disj_int"))
        tags.append(mode)
        if mode == "bounded_int":
            lo = rng.randint(0, 8)
            hi = lo + rng.randint(4, 25)
            default = rng.randint(lo + 1, hi - 1)
            override = rng.randint(lo + 1, hi - 1)
            alt = rng.randint(lo + 1, hi - 1)
            return (
                f"*{default} | (int & >{lo} & <{hi})",
                str(override),
                str(alt),
            )
        a = rng.randint(0, 90)
        if mode == "default_int":
            b = rng.randint(0, 90)
            return f"*{a} | int", str(b), str(b + rng.randint(1, 9))
        if mode == "disj_int":
            b = a + rng.randint(1, 20)
            v = a + rng.randint(21, 60)
            return f"*{a} | {b} | int", str(v), str(v + rng.randint(1, 9))
        v = rng.randint(0, 99)
        return f"*{a} | int", str(v), str(v + rng.randint(1, 9))
    if typ == "string":
        mode = _pick(rng, ("default_string", "plain_string"))
        tags.append(mode)
        s = _pick(rng, _STRING_POOL)
        t = _pick(rng, [x for x in _STRING_POOL if x != s])
        alt = _pick(rng, [x for x in _STRING_POOL if x != t])
        return f"*{_cue_str(s)} | string", _cue_str(t), _cue_str(alt)
    if typ == "bool":
        mode = _pick(rng, ("default_true", "default_false", "plain_bool"))
        tags.append(mode)
        default = _pick(rng, ("true", "false"))
        value = _pick(rng, ("true", "false"))
        alt = "false" if value == "true" else "true"
        return f"*{default} | bool", value, alt
    if typ == "list":
        tags.append("default_list")
        n = rng.randint(1, 5)

        def list_lit() -> str:
            elems = ", ".join(
                str(rng.randint(0, 20)) for _ in range(rng.randint(1, 3))
            )
            return "[" + elems + "]"

        return f"*[{n}] | [...int]", list_lit(), list_lit()
    tags.append("nested_struct_literal")
    return _struct_expr(rng, [], tags, 1, used), None, None


def _build_combinatorial_definition(
    rng: random.Random,
) -> dict[str, Any]:
    # Reserve top-level labels used by the usage/disjunction wrapper; CUE's
    # let/alias scope check rejects a let colliding with these field names.
    used: set[str] = {"u", "v", "w", "bad", "x", "y", "tag"}
    scope: list[tuple[str, str]] = []
    overrides: list[tuple[str, str, str]] = []
    lines: list[str] = []
    tags: list[str] = []
    type_names: list[str] = []
    field_count = rng.randint(2, 5)
    for fi in range(field_count):
        name = _fresh_name(rng, used)
        if name is None:
            break
        if not scope:
            typ = _pick(rng, ("int", "string", "bool", "list", "struct"))
        else:
            typ = _pick(rng, ("int", "int", "string", "bool", "list", "struct"))
        type_names.append(typ)
        if fi == 0 or rng.random() < 0.45:
            decl, override, alt = _base_field(rng, typ, tags, used)
        else:
            decl = _expr_for_type(rng, typ, scope, tags, used)
            override = None
            alt = None
        lines.append(f"  {name}: {decl}")
        scope.append((name, typ))
        if override is not None and alt is not None:
            overrides.append((name, override, alt))
        if fi >= 1 and rng.random() < 0.22:
            let_name = _fresh_name(rng, used)
            use_name = _fresh_name(rng, used)
            if let_name is not None and use_name is not None:
                let_expr = _int_expr(rng, scope, tags)
                lines.append(f"  let {let_name} = {let_expr}")
                scope.append((let_name, "int"))
                # CUE rejects an unreferenced let; add a real field that uses it.
                lines.append(f"  {use_name}: {let_name} + {rng.randint(1, 9)}")
                scope.append((use_name, "int"))
                type_names.append("int")
                tags.append("let")
        if fi >= 1 and rng.random() < 0.22:
            body_name = _fresh_name(rng, used)
            if body_name is not None:
                cond = _bool_expr(rng, scope, tags)
                body_type = _pick(rng, ("int", "string"))
                body_val = _expr_for_type(rng, body_type, scope, tags, used)
                lines.append(f"  if {cond} {{")
                lines.append(f"    {body_name}: {body_val}")
                lines.append("  }")
                tags.append("if_field")
        if rng.random() < 0.16:
            emb_name = _fresh_name(rng, used)
            if emb_name is not None:
                emb_val = _expr_for_type(
                    rng, _pick(rng, ("int", "string")), scope, tags, used
                )
                lines.append("  {")
                lines.append(f"    {emb_name}: {emb_val}")
                lines.append("  }")
                tags.append("embed")
        if rng.random() < 0.12:
            lines.append(f'  [=~"^__never_{rng.randint(1, 9)}$"]: int')
            tags.append("pattern")
    return {
        "lines": lines,
        "overrides": overrides,
        "scope": scope,
        "type_names": type_names,
        "tags": tags,
    }


def _usage_lines(rng: random.Random, built: dict[str, Any], def_ref: str) -> tuple[list[str], list[str]]:
    overrides: list[tuple[str, str, str]] = built["overrides"]
    usage: list[str] = []
    tags: list[str] = []
    if not overrides:
        usage.append(f"u: {def_ref}")
        tags.append("usage_bare")
    else:
        k = rng.randint(1, len(overrides))
        chosen = rng.sample(overrides, k=k)
        body = ", ".join(f"{name}: {val}" for name, val, _alt in chosen)
        style = _pick(rng, ("bare", "override", "two_instances"))
        if style == "bare":
            usage.append(f"u: {def_ref}")
            tags.append("usage_bare")
        elif style == "override":
            usage.append(f"u: {def_ref} & {{{body}}}")
            tags.append("usage_override")
        else:
            usage.append(f"u: {def_ref}")
            alt_body = ", ".join(f"{name}: {alt}" for name, _val, alt in chosen)
            usage.append(f"v: {def_ref} & {{{alt_body}}}")
            tags.append("usage_two_instances")
    return usage, tags


def _maybe_disjunction_field(rng: random.Random, tags: list[str]) -> list[str]:
    if rng.random() >= 0.28:
        return []
    a = rng.randint(1, 20)
    b = rng.randint(21, 50)
    t0 = rng.randint(0, 3)
    t1 = t0 + rng.randint(1, 3)
    inc = rng.randint(1, 5)
    lines = [
        f"w: ({{x: {a}, y: x, tag: {t0}}} | {{x: {b}, y: x + {inc}, tag: {t1}}}) & {{tag: {t0}}}"
    ]
    tags.append("struct_disjunction")
    return lines


def _gen_independent(rng: random.Random, index: int) -> GeneratedCase:
    """Bounded combinatorial generator independent of the bug-specific shapes."""
    built = _build_combinatorial_definition(rng)
    usage, usage_tags = _usage_lines(rng, built, "#D")
    disj = _maybe_disjunction_field(rng, built["tags"])
    negative = rng.random() < 0.12
    if negative:
        # Intentionally contradictory constraint: a negative input that must be
        # rejected by both evaluators (and must never count as accepted).
        usage = [*usage, "bad: 1 & 2"]
        usage_tags = [*usage_tags, "intentional_conflict"]
    body_lines = ["#D: {", *built["lines"], "}"]
    src = "\n".join(body_lines + usage + disj) + "\n"
    sig = (
        "independent:single:"
        f"polarity={'negative' if negative else 'positive'}:"
        f"fields={len(built['type_names'])}:"
        f"types={','.join(built['type_names'])}:"
        f"ops={','.join(sorted(set(built['tags'] + usage_tags)))}"
    )
    return _case(f"independent_{index}", "independent", src, signature=sig)


def _gen_multi_file(rng: random.Random, index: int) -> GeneratedCase:
    built = _build_combinatorial_definition(rng)
    usage, usage_tags = _usage_lines(rng, built, "#D")
    schema = "\n".join(["package app", "", "#D: {", *built["lines"], "}"]) + "\n"
    main = "\n".join(["package app", "", *usage]) + "\n"
    files = {"main.cue": main, "schema.cue": schema}
    sig = (
        "multi_file:"
        f"fields={len(built['type_names'])}:"
        f"types={','.join(built['type_names'])}:"
        f"ops={','.join(sorted(set(built['tags'] + usage_tags)))}"
    )
    return _case(
        f"multi_file_{index}",
        "multi_file",
        "",
        files=files,
        inputs=["main.cue", "schema.cue"],
        mode="multi_file",
        signature=sig,
    )


def _gen_cross_module(rng: random.Random, index: int) -> GeneratedCase:
    built = _build_combinatorial_definition(rng)
    usage, usage_tags = _usage_lines(rng, built, "dep.#D")
    module_cue = (
        'module: "example.com/m@v0"\n'
        "language: {\n"
        '  version: "v0.9.0"\n'
        "}\n"
    )
    dep_cue = "\n".join(["package dep", "", "#D: {", *built["lines"], "}"]) + "\n"
    app_cue = (
        "package app\n"
        'import "example.com/m/dep"\n\n'
        + "\n".join(usage)
        + "\n"
    )
    files = {
        "cue.mod/module.cue": module_cue,
        "dep/dep.cue": dep_cue,
        "app/main.cue": app_cue,
    }
    sig = (
        "cross_module:"
        f"fields={len(built['type_names'])}:"
        f"types={','.join(built['type_names'])}:"
        f"ops={','.join(sorted(set(built['tags'] + usage_tags)))}"
    )
    return _case(
        f"cross_module_{index}",
        "cross_module",
        "",
        files=files,
        inputs=["app"],
        mode="package_dir",
        signature=sig,
    )


TARGETED_GENERATORS: tuple[Callable[[random.Random, int], GeneratedCase], ...] = (
    _gen_default_dep,
    _gen_multi_instance,
    _gen_repeated_decl,
    _gen_if_cond,
    _gen_if_order,
    _gen_dynamic_label,
    _gen_for_comp,
    _gen_disjunction,
    _gen_pattern,
    _gen_embed_quoted,
    _gen_let_alias,
    _gen_nested,
    _gen_numeric_unicode,
    _gen_list_nested,
    _gen_optional_required,
    _gen_closure,
)

ALL_GENERATORS: tuple[Callable[[random.Random, int], GeneratedCase], ...] = (
    *TARGETED_GENERATORS,
    _gen_independent,
    _gen_multi_file,
    _gen_cross_module,
)
COMBINATORIAL_GENERATORS: tuple[Callable[[random.Random, int], GeneratedCase], ...] = (
    _gen_independent,
    _gen_multi_file,
    _gen_cross_module,
)


def _generator_pool(generator: str) -> tuple[Callable[[random.Random, int], GeneratedCase], ...]:
    if generator == "targeted":
        return TARGETED_GENERATORS
    if generator == "independent":
        return (_gen_independent,)
    if generator == "multi_file":
        return (_gen_multi_file,)
    if generator == "cross_module":
        return (_gen_cross_module,)
    if generator == "all":
        return ALL_GENERATORS
    raise ValueError(f"unknown generator mode: {generator!r}")


class CaseStream:
    """Deterministic unique generator stream shared by count/target modes."""

    def __init__(
        self,
        seeds: Sequence[int],
        *,
        generator: str = "all",
        max_attempts: int | None = None,
    ) -> None:
        if not seeds:
            raise ValueError("at least one seed is required")
        self.seeds = list(seeds)
        self.generator = generator
        self.pool = _generator_pool(generator)
        self.seen: set[str] = set()
        self.attempts = 0
        self.index = 0
        self.max_attempts = max_attempts
        self.seed_usage: dict[str, int] = {}

    def next_unique(self) -> GeneratedCase:
        while self.max_attempts is None or self.attempts < self.max_attempts:
            idx = self.index
            seed = self.seeds[idx % len(self.seeds)]
            rng = _rng_for(seed, idx)
            if self.generator == "all":
                # In all-generator campaigns most cases come from the unbounded
                # combinatorial generators; the fixed-space targeted families
                # still appear regularly without exhausting the attempt budget.
                if idx % 4 == 0:
                    gen_fn = TARGETED_GENERATORS[(idx // 4) % len(TARGETED_GENERATORS)]
                else:
                    gen_fn = COMBINATORIAL_GENERATORS[idx % len(COMBINATORIAL_GENERATORS)]
            else:
                gen_fn = self.pool[(idx + seed) % len(self.pool)]
            item = gen_fn(rng, idx)
            self.attempts += 1
            self.index += 1
            fingerprint = json.dumps(item.case["files"], sort_keys=True, ensure_ascii=False)
            if fingerprint in self.seen:
                continue
            self.seen.add(fingerprint)
            item.seed = seed
            item.index = idx
            item.case["seed"] = seed
            item.case["generator_index"] = idx
            item.case["structure_signature"] = item.signature
            self.seed_usage[str(seed)] = self.seed_usage.get(str(seed), 0) + 1
            return item
        raise RuntimeError(
            f"generator stream exhausted max_attempts={self.max_attempts} "
            f"after {len(self.seen)} unique cases"
        )


def generate_cases(
    seeds: Sequence[int],
    count: int,
    *,
    generator: str = "all",
    max_attempts: int | None = None,
) -> tuple[list[GeneratedCase], dict[str, Any]]:
    if count <= 0:
        raise ValueError("count must be positive")
    limit = max_attempts if max_attempts is not None else max(count * 4 + 1024, 4096)
    stream = CaseStream(seeds, generator=generator, max_attempts=limit)
    unique: list[GeneratedCase] = []
    while len(unique) < count:
        try:
            unique.append(stream.next_unique())
        except RuntimeError as exc:
            raise RuntimeError(
                f"generator produced only {len(unique)}/{count} unique cases "
                f"in {stream.attempts} attempts (max_attempts={limit})"
            ) from exc
    for i, item in enumerate(unique):
        base = str(item.case["id"])
        item.case["id"] = f"{base}#{i}"
    coverage: dict[str, Any] = {
        "family_counts": {},
        "structural_templates": len({x.signature for x in unique}),
        "signature_counts": {},
        "seed_usage": dict(stream.seed_usage),
        "generated_attempts": stream.attempts,
        "unique_cases": len(unique),
    }
    fam = coverage["family_counts"]
    sig_counts = coverage["signature_counts"]
    for item in unique:
        fam[item.family] = fam.get(item.family, 0) + 1
        sig_counts[item.signature] = sig_counts.get(item.signature, 0) + 1
    return unique, coverage


# ---------------------------------------------------------------------------
# Regression manifest handling
# ---------------------------------------------------------------------------


OLD_FAILURE_CATEGORIES = frozenset(
    {
        CAT_SILENT,
        CAT_WRONG_ACCEPT,
        CAT_WRONG_REJECT,
        CAT_DIAGNOSTIC_MISMATCH,
        CAT_UNKNOWN_REJECT,
    }
)
OLD_ALLOWED_CATEGORIES = OLD_FAILURE_CATEGORIES | {CAT_MATCH, CAT_BOTH_REJECT}

# Filled from the frozen Batch 1 baseline manifest; additional cases may be
# appended later, but these IDs must never disappear.
BASELINE_REQUIRED_IDS: frozenset[str] = frozenset(
    {
        "v035_b1_default_override_dep",
        "v035_b1_swap_order",
        "v035_b1_nested_struct",
        "v035_b1_list_ref",
        "v035_b1_interp",
        "v035_b1_chain",
        "v035_b2_if_field_lost",
        "v035_b2_if_true_to_false",
        "v035_b2_if_false_to_true_override",
        "v035_b3a_should_reject",
        "v035_b3b_should_accept",
        "v035_b4_no_default_arith",
        "v035_b4_no_default_ref",
        "v035_b5a_inline_correct",
        "v035_b5b_separate_decls",
        "v035_b5b_swap_conjuncts",
        "v035_b5c_inline_conjunct",
        "v035_p03_multi_instance",
        "v035_p04_nested_outer",
        "v035_p05_nested_shadow",
        "v035_p06_nested_chain",
        "v035_p07_let_dep",
        "v035_p09_list_unify",
        "v035_p10_disjunction_x",
        "v035_p11_standalone_def",
        "v035_p13_dynamic_label_dep",
        "v035_p14_if_same_struct_dup",
        "v035_p15_if_default_true_override",
        "v035_p16_if_default_true_override_extra",
        "v035_p17_nested_list_dep",
        "v035_p18_embed_outer_conjunction",
        "v035_p19_definition_constraint_self",
        "v035_p20_default_override_string",
        "v035_q04_for_comp_dep",
        "v035_q05_nested_external_valid",
        "v035_q06_nested_external_conflict",
        "v035_q07_embed_base_dep",
        "v035_q08_embed_base_outer_extra",
        "v035_q09_embed_inline_outer_dep",
        "v035_q10_if_derived_cond",
        "v035_q11_regular_def_dep",
        "v035_q12_three_way",
        "v035_q13_three_way_repeat_decl",
        "v035_q15_nested_def_in_outer_dep",
        "v035_q16_alias_field_dep",
        "v035_q17_let_top_dep",
        "v035_q18_multiple_refs",
        "v035_b8_quoted_right_constrains_left",
        "v035_t08_inline_embed_nested_decl_ok",
        "v035_r01_quoted_field_shadow",
        "v035_r02_if_order_a",
        "v035_r02_if_order_b",
        "v035_r03_pattern_dep",
        "v035_r04_direct_ref_cycle_ok",
        "v035_r04_direct_ref_cycle_plus1",
        "v035_r04_cond_self_cycle_2",
        "v035_r04_cond_self_cycle_1",
        "v035_r05_embed_no_lexical_bind",
        "v035_r05_inline_embed_direct",
        "v035_r06_comprehension_generated_visible",
        "v035_r06_existing_test_equiv",
        "v035_r07_cond_self_dep_a",
        "v035_r07_cond_self_dep_b",
        "v035_r08_disj_fold",
        "v035_r08_disj_fold_swap",
        "v035_r08_disj_then_y2",
        "v035_r08_disj_then_y3",
        "v035_r09_cond_self_literal",
        "v035_r10_default_cond_external_1",
        "v035_r10_default_cond_no_external",
        "v035_r10_int_cond_external_1",
        "v035_r11_cond_external_conflict",
        "v035_r12_cond_false_cycle",
        "v035_r12_cond_false_cycle_plus_y",
        "v035_r13_retract_conflict",
        "v035_r13_real_conflict",
        "v035_r14_false_undefined",
        "v035_r15_forward_ref_default",
        "v035_r15_forward_ref_no_default",
        "v035_t01_disj_embed_top_ref",
        "v035_t02_disj_embed_default_top",
        "v035_t03_comprehension_disj_embed_ref",
        "v035_t05_cross_dependent_disj_embeds",
        "v035_t06_indirect_let_disj",
        "v035_t07_forward_comp_chain",
    }
)
BASELINE_REQUIRED_FAILURE_IDS: frozenset[str] = frozenset(
    {
        "v035_b1_default_override_dep",
        "v035_b1_swap_order",
        "v035_b1_nested_struct",
        "v035_b1_list_ref",
        "v035_b1_interp",
        "v035_b1_chain",
        "v035_b2_if_field_lost",
        "v035_b3a_should_reject",
        "v035_b3b_should_accept",
        "v035_b4_no_default_arith",
        "v035_b4_no_default_ref",
        "v035_b5b_separate_decls",
        "v035_b5b_swap_conjuncts",
        "v035_b5c_inline_conjunct",
        "v035_p03_multi_instance",
        "v035_p04_nested_outer",
        "v035_p06_nested_chain",
        "v035_p07_let_dep",
        "v035_p09_list_unify",
        "v035_p13_dynamic_label_dep",
        "v035_p15_if_default_true_override",
        "v035_p16_if_default_true_override_extra",
        "v035_p17_nested_list_dep",
        "v035_p19_definition_constraint_self",
        "v035_p20_default_override_string",
        "v035_q04_for_comp_dep",
        "v035_q06_nested_external_conflict",
        "v035_q07_embed_base_dep",
        "v035_q09_embed_inline_outer_dep",
        "v035_q10_if_derived_cond",
        "v035_q11_regular_def_dep",
        "v035_q12_three_way",
        "v035_q13_three_way_repeat_decl",
        "v035_q16_alias_field_dep",
        "v035_q17_let_top_dep",
        "v035_q18_multiple_refs",
        "v035_b8_quoted_right_constrains_left",
        "v035_r01_quoted_field_shadow",
        "v035_r02_if_order_a",
        "v035_r03_pattern_dep",
        "v035_r04_direct_ref_cycle_ok",
        "v035_r04_direct_ref_cycle_plus1",
        "v035_r04_cond_self_cycle_2",
        "v035_r04_cond_self_cycle_1",
        "v035_r05_embed_no_lexical_bind",
        "v035_r06_comprehension_generated_visible",
        "v035_r06_existing_test_equiv",
        "v035_r07_cond_self_dep_a",
        "v035_r07_cond_self_dep_b",
        "v035_r08_disj_fold",
        "v035_r08_disj_fold_swap",
        "v035_r10_default_cond_no_external",
        "v035_r10_int_cond_external_1",
        "v035_r12_cond_false_cycle",
        "v035_r12_cond_false_cycle_plus_y",
        "v035_r13_retract_conflict",
        "v035_r14_false_undefined",
        "v035_t01_disj_embed_top_ref",
        "v035_t02_disj_embed_default_top",
        "v035_t03_comprehension_disj_embed_ref",
        "v035_t05_cross_dependent_disj_embeds",
        "v035_t06_indirect_let_disj",
        "v035_t07_forward_comp_chain",
    }
)


def validate_regression_manifest(
    entries: Sequence[dict[str, Any]],
    *,
    require_baseline: bool = False,
) -> list[dict[str, Any]]:
    if not entries:
        raise ValueError("regression manifest must contain non-empty cases")
    seen: set[str] = set()
    out: list[dict[str, Any]] = []
    for idx, item in enumerate(entries):
        if not isinstance(item, dict):
            raise ValueError(f"manifest[{idx}] must be an object")
        cid = item.get("id")
        if not isinstance(cid, str) or not cid:
            raise ValueError(f"manifest[{idx}] missing non-empty id")
        if cid in seen:
            raise ValueError(f"duplicate manifest id: {cid}")
        seen.add(cid)
        files = item.get("files")
        if not isinstance(files, dict) or not files:
            raise ValueError(f"{cid}: missing non-empty files")
        for rel, text in files.items():
            _normalize_case_rel_path(rel)
            if not isinstance(text, str):
                raise ValueError(f"{cid}: file content for {rel!r} must be a string")
        try:
            _case_input_spec(item)
        except ValueError as exc:
            raise ValueError(f"{cid}: invalid execution input spec: {exc}") from exc
        expect = item.get("expect")
        if expect not in ("ok", "error"):
            raise ValueError(f"{cid}: expect must be 'ok' or 'error'")
        if expect == "ok":
            if "expected_json" not in item:
                raise ValueError(f"{cid}: expect='ok' requires expected_json")
            if "expected_error_kind" in item:
                raise ValueError(f"{cid}: expect='ok' must not set expected_error_kind")
        else:
            kind = item.get("expected_error_kind")
            if not isinstance(kind, str) or kind not in DIAG_KINDS or kind == DIAG_UNKNOWN:
                raise ValueError(
                    f"{cid}: expect='error' requires known expected_error_kind"
                )
            for field_name in ("expected_error_paths", "expected_error_substrings"):
                raw_list = item.get(field_name)
                if raw_list is not None and (
                    not isinstance(raw_list, list)
                    or not all(isinstance(x, str) and x for x in raw_list)
                ):
                    raise ValueError(f"{cid}: {field_name} must be a list of non-empty strings")
        v034_expected = item.get("v034_expected")
        if v034_expected not in OLD_ALLOWED_CATEGORIES:
            raise ValueError(f"{cid}: invalid/missing v034_expected {v034_expected!r}")
        v034_must_fail = item.get("v034_must_fail")
        if not isinstance(v034_must_fail, bool):
            raise ValueError(f"{cid}: v034_must_fail must be a JSON boolean")
        if v034_must_fail != (v034_expected in OLD_FAILURE_CATEGORIES):
            raise ValueError(
                f"{cid}: v034_must_fail={v034_must_fail} inconsistent with "
                f"v034_expected={v034_expected!r}"
            )
        out.append(item)
    if require_baseline:
        ids = {str(x["id"]) for x in out}
        missing_ids = sorted(BASELINE_REQUIRED_IDS - ids)
        if missing_ids:
            raise ValueError(f"manifest missing required baseline case IDs: {missing_ids}")
        failure_ids = {
            str(x["id"]) for x in out if x.get("v034_must_fail") is True
        }
        missing_failures = sorted(BASELINE_REQUIRED_FAILURE_IDS - failure_ids)
        if missing_failures:
            raise ValueError(
                "manifest missing required v0.3.4 failure IDs: " + repr(missing_failures)
            )
    return out


def load_regression_manifest(
    path: Path,
    *,
    require_baseline: bool = False,
) -> list[dict[str, Any]]:
    raw = parse_json_strict(path.read_text(encoding="utf-8"))
    if not isinstance(raw, dict):
        raise ValueError("manifest must be a JSON object with schema_version and cases")
    if raw.get("schema_version") != Decimal(1):
        raise ValueError("manifest schema_version must be 1")
    entries = raw.get("cases")
    if not isinstance(entries, list):
        raise ValueError("manifest must contain a 'cases' list")
    return validate_regression_manifest(entries, require_baseline=require_baseline)


def stderr_has_expected_paths(stderr: str, paths: Sequence[str]) -> bool:
    actual = set(extract_diagnostic_paths(stderr))
    return set(paths).issubset(actual)


def _diagnostic_entries_for(diagnostic: DiagnosticInfo | None) -> list[DiagnosticEntry]:
    if diagnostic is None:
        return [DiagnosticEntry(path=None, kind=DIAG_UNKNOWN, line="")]
    if diagnostic.entries:
        return list(diagnostic.entries)
    if diagnostic.paths:
        return [
            DiagnosticEntry(path=path, kind=diagnostic.kind, line="")
            for path in diagnostic.paths
        ]
    return [DiagnosticEntry(path=None, kind=diagnostic.kind, line="")]


def _check_error_expectation(
    case: dict[str, Any],
    outcome: ToolOutcome,
    label: str,
) -> str | None:
    if outcome.status != "semantic_reject":
        return f"{label} did not semantically reject: {outcome.status}: {outcome.detail}"
    expected_kind = case["expected_error_kind"]
    entries = _diagnostic_entries_for(outcome.diagnostic)
    # A resource limit is never allowed to hide behind or substitute for an
    # expected language-semantic diagnostic.
    resource_entries = [e for e in entries if e.kind == DIAG_RESOURCE]
    if resource_entries and expected_kind != DIAG_RESOURCE:
        return f"{label} contains unexpected ResourceLimit diagnostic"
    wrong_kinds = [
        (e.path, e.kind) for e in entries if e.kind != expected_kind
    ]
    if wrong_kinds:
        return (
            f"{label} diagnostic kind/path mismatch: {wrong_kinds!r} != "
            f"expected kind {expected_kind!r}"
        )
    paths = list(case.get("expected_error_paths") or [])
    if paths:
        entry_paths = {e.path for e in entries if e.path}
        missing = [p for p in paths if p not in entry_paths]
        if missing:
            return f"{label} stderr missing diagnostic path(s): {missing!r}"
    elif not any(e.kind == expected_kind for e in entries):
        return f"{label} stderr missing expected error kind {expected_kind!r}"
    for sub in case.get("expected_error_substrings") or []:
        if str(sub) not in outcome.stderr:
            return f"{label} stderr missing expected substring: {sub!r}"
    return None


def check_official_expectation(case: dict[str, Any], out: CaseOutcome) -> str | None:
    official = out.official
    expect = case["expect"]
    if expect == "ok":
        if official.status != "success":
            return f"official did not succeed: {official.status}: {official.detail}"
        expected = case["expected_json"]
        if not json_equal_strict(official.json_value, expected):
            return "official JSON differs from manifest expected_json: " + explain_json_diff(
                official.json_value, expected
            )
        return None
    return _check_error_expectation(case, official, "official")


def check_fixed_expectation(case: dict[str, Any], out: CaseOutcome) -> str | None:
    cs = out.cuesmith
    expect = case["expect"]
    if expect == "ok":
        if cs.status != "success":
            return f"cuesmith did not succeed: {cs.status}: {cs.detail}"
        expected = case["expected_json"]
        if not json_equal_strict(cs.json_value, expected):
            return "cuesmith JSON differs from expected_json: " + explain_json_diff(
                cs.json_value, expected
            )
        return None
    return _check_error_expectation(case, cs, "cuesmith")


# ---------------------------------------------------------------------------
# Reporting helpers
# ---------------------------------------------------------------------------


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def query_version(cmd: list[str], timeout: float) -> str:
    try:
        proc = subprocess.run(
            cmd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
            text=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    out, _ = _decode_stream_strict(proc.stdout, "stdout")
    err, _ = _decode_stream_strict(proc.stderr, "stderr")
    return (out or err).strip()


def binary_info(path_str: str, timeout: float, *, is_cue: bool) -> dict[str, Any]:
    p = Path(path_str)
    info: dict[str, Any] = {"path": str(p.resolve()) if p.exists() else path_str}
    if p.is_file():
        info["sha256"] = sha256_file(p)
        info["bytes"] = p.stat().st_size
    cmd = [str(p), "version"] if is_cue else [str(p), "--version"]
    info["version"] = query_version(cmd, timeout)
    return info


def _sha256_matches(actual: str, expected: str | None) -> bool:
    if not expected:
        return True
    exp = expected.strip().lower()
    act = actual.strip().lower()
    return bool(exp) and (act == exp or act.startswith(exp))


def validate_binary_pair(
    cue_bin: str,
    cuesmith_bin: str,
    timeout: float,
    *,
    expected_cue_version: str = "v0.12.1",
    expected_cuesmith_version: str | None = None,
    expected_cue_sha256: str | None = None,
    expected_cuesmith_sha256: str | None = None,
    require_old_v034: bool = False,
) -> dict[str, Any]:
    cue_info = binary_info(cue_bin, timeout, is_cue=True)
    cs_info = binary_info(cuesmith_bin, timeout, is_cue=False)
    if not cue_info.get("sha256") or not cs_info.get("sha256"):
        raise SystemExit("both --cue-bin and --cuesmith-bin must be existing files")
    cue_resolved = Path(cue_bin).resolve()
    cs_resolved = Path(cuesmith_bin).resolve()
    if cue_resolved == cs_resolved or cue_info["sha256"] == cs_info["sha256"]:
        raise SystemExit(
            "refusing differential run: --cue-bin and --cuesmith-bin are the same binary/content"
        )
    cue_ver = str(cue_info.get("version", ""))
    if expected_cue_version and expected_cue_version not in cue_ver:
        raise SystemExit(
            f"official cue version mismatch: expected substring {expected_cue_version!r}, got {cue_ver!r}"
        )
    if not re.search(r"cue version\s+v?\d+\.\d+\.\d+", cue_ver):
        raise SystemExit(f"cannot parse official cue version from {cue_ver!r}")
    cs_ver = str(cs_info.get("version", ""))
    if "cuesmith" not in cs_ver.lower() or not re.search(r"\d+\.\d+\.\d+", cs_ver):
        raise SystemExit(f"cannot parse CueSmith product/version from {cs_ver!r}")
    if expected_cuesmith_version and expected_cuesmith_version not in cs_ver:
        raise SystemExit(
            f"CueSmith version mismatch: expected {expected_cuesmith_version!r}, got {cs_ver!r}"
        )
    if require_old_v034 and "0.3.4" not in cs_ver:
        raise SystemExit(f"old-v034 mode requires CueSmith 0.3.4, got {cs_ver!r}")
    if not _sha256_matches(cue_info["sha256"], expected_cue_sha256):
        raise SystemExit(
            f"official cue SHA-256 mismatch: got {cue_info['sha256']}, expected {expected_cue_sha256!r}"
        )
    if not _sha256_matches(cs_info["sha256"], expected_cuesmith_sha256):
        raise SystemExit(
            f"CueSmith SHA-256 mismatch: got {cs_info['sha256']}, expected {expected_cuesmith_sha256!r}"
        )
    return {
        "cue": cue_info,
        "cuesmith": cs_info,
        "v034_binary_note": (
            "local native build from commit 5747e22; eval/ matches tag v0.3.4; "
            "not the published release archive asset"
        ),
    }


def outcome_to_json_record(
    out: CaseOutcome,
    *,
    include_files: bool = False,
) -> dict[str, Any]:
    rec: dict[str, Any] = {
        "id": out.id,
        "family": out.family,
        "category": out.category,
        "fingerprint": outcome_fingerprint(out),
        "detail": out.detail,
        "official_status": out.official.status,
        "cuesmith_status": out.cuesmith.status,
        "elapsed_seconds": round(out.elapsed_seconds, 4),
    }
    if out.official.diagnostic is not None:
        rec["official_error_kind"] = out.official.diagnostic.kind
        rec["official_error_paths"] = list(out.official.diagnostic.paths)
    if out.cuesmith.diagnostic is not None:
        rec["cuesmith_error_kind"] = out.cuesmith.diagnostic.kind
        rec["cuesmith_error_paths"] = list(out.cuesmith.diagnostic.paths)
    if out.official.status == "success":
        rec["official_json"] = out.official.json_value
    if out.cuesmith.status == "success":
        rec["cuesmith_json"] = out.cuesmith.json_value
    if out.official.stdout:
        rec["official_stdout"] = out.official.stdout
    if out.cuesmith.stdout:
        rec["cuesmith_stdout"] = out.cuesmith.stdout
    if out.official.stderr:
        rec["official_stderr"] = out.official.stderr
    if out.cuesmith.stderr:
        rec["cuesmith_stderr"] = out.cuesmith.stderr
    if out.shrink_steps:
        rec["shrink_steps"] = out.shrink_steps
    if out.minimized_files is not None:
        rec["minimized_files"] = out.minimized_files
        rec["shrink_revalidated"] = out.shrink_revalidated
    if include_files:
        rec["files"] = out.case.get("files", {})
    return rec


def failure_records_without_shrink(
    failures: Sequence[CaseOutcome],
) -> list[dict[str, Any]]:
    return [
        outcome_to_json_record(out, include_files=True) for out in failures
    ]


def _json_default(obj: Any) -> Any:
    if isinstance(obj, Decimal):
        # Lossless decimal string; never collapse high-precision numbers through
        # float when writing reports.  allow_nan=False rejects non-finite floats.
        return str(obj)
    return str(obj)


def write_json_report(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(
            payload,
            ensure_ascii=False,
            indent=2,
            default=_json_default,
            allow_nan=False,
        )
        + "\n",
        encoding="utf-8",
    )


# ---------------------------------------------------------------------------
# Random run / regression run drivers
# ---------------------------------------------------------------------------


def _new_run_stats() -> dict[str, int]:
    return {
        "generated": 0,
        "unique": 0,
        "official_accepted": 0,
        "official_rejected": 0,
        "both_success": 0,
        "both_success_match": 0,
        "silent_wrong": 0,
        "wrong_accept": 0,
        "wrong_reject": 0,
        "diagnostic_mismatch": 0,
        "both_reject": 0,
        "host_io_error": 0,
        "timeout": 0,
        "crash": 0,
        "runtime_fault": 0,
        "unknown_reject": 0,
        "flaky": 0,
        "manifest_invalid": 0,
    }


def _accumulate_outcome(
    out: CaseOutcome,
    stats: dict[str, int],
    failures: list[CaseOutcome],
    accepted_signatures: set[str],
    accepted_families: set[str],
) -> None:
    if out.official.status == "success":
        stats["official_accepted"] += 1
        sig = out.case.get("structure_signature")
        if sig:
            accepted_signatures.add(str(sig))
        accepted_families.add(out.family)
    elif out.official.status == "semantic_reject":
        stats["official_rejected"] += 1
    if out.official.status == "success" and out.cuesmith.status == "success":
        stats["both_success"] += 1
    cat = out.category
    mapping = {
        CAT_MATCH: "both_success_match",
        CAT_SILENT: "silent_wrong",
        CAT_WRONG_ACCEPT: "wrong_accept",
        CAT_WRONG_REJECT: "wrong_reject",
        CAT_DIAGNOSTIC_MISMATCH: "diagnostic_mismatch",
        CAT_BOTH_REJECT: "both_reject",
        CAT_HOST_IO: "host_io_error",
        CAT_TIMEOUT: "timeout",
        CAT_CRASH: "crash",
        CAT_RUNTIME_FAULT: "runtime_fault",
        CAT_UNKNOWN_REJECT: "unknown_reject",
        CAT_FLAKY: "flaky",
        CAT_MANIFEST_INVALID: "manifest_invalid",
    }
    key = mapping.get(cat)
    if key is not None:
        stats[key] += 1
    if cat in FAILURE_CATEGORIES:
        failures.append(out)


def run_random(
    args: argparse.Namespace,
    *,
    seeds: list[int],
) -> int:
    cue_bin = str(Path(args.cue_bin).resolve()) if Path(args.cue_bin).exists() else str(args.cue_bin)
    cs_bin = str(Path(args.cuesmith_bin).resolve()) if Path(args.cuesmith_bin).exists() else str(args.cuesmith_bin)
    require_old = bool(args.old_version) or args.expectation == "old-v034"
    binary_payload = validate_binary_pair(
        cue_bin,
        cs_bin,
        args.timeout,
        expected_cue_version=args.expected_cue_version,
        expected_cuesmith_version=args.expected_cuesmith_version,
        expected_cue_sha256=args.expected_cue_sha256,
        expected_cuesmith_sha256=args.expected_cuesmith_sha256,
        require_old_v034=require_old,
    )

    t0 = time.monotonic()
    target = int(args.target_official_accepted or 0)
    count_arg = args.count
    stats = _new_run_stats()
    failures: list[CaseOutcome] = []
    split_log_all: list[dict[str, Any]] = []
    exec_total = {
        "batches_evaluated": 0,
        "case_attempts": 0,
        "retries": 0,
        "flaky": 0,
        "protocol_errors": 0,
    }
    accepted_signatures: set[str] = set()
    accepted_families: set[str] = set()
    coverage: dict[str, Any] = {
        "family_counts": {},
        "structural_templates": 0,
        "signature_counts": {},
        "accepted_structural_templates": 0,
        "seed_usage": {},
        "generated_attempts": 0,
        "unique_cases": 0,
    }
    cases_executed: list[dict[str, Any]] = []

    def merge_exec(stats_one: dict[str, int]) -> None:
        for k in exec_total:
            exec_total[k] += int(stats_one.get(k, 0))

    def merge_coverage_items(items: Sequence[GeneratedCase]) -> None:
        fam = coverage["family_counts"]
        sig_counts = coverage["signature_counts"]
        for item in items:
            fam[item.family] = fam.get(item.family, 0) + 1
            sig_counts[item.signature] = sig_counts.get(item.signature, 0) + 1
            coverage["unique_cases"] += 1
        coverage["structural_templates"] = len(sig_counts)

    if target > 0:
        count_limit = int(count_arg) if count_arg and int(count_arg) > 0 else None
        max_attempts = (
            int(args.max_attempts)
            if args.max_attempts and int(args.max_attempts) > 0
            else max(target * 4 + 1024, 4096)
        )
        stream = CaseStream(seeds, generator=args.generator, max_attempts=max_attempts)
        exhausted = False
        while stats["official_accepted"] < target and (
            count_limit is None or len(cases_executed) < count_limit
        ):
            need = max(1, int(args.batch_size))
            if count_limit is not None:
                need = min(need, count_limit - len(cases_executed))
            batch_items: list[GeneratedCase] = []
            for _ in range(need):
                try:
                    batch_items.append(stream.next_unique())
                except RuntimeError:
                    exhausted = True
                    break
            if not batch_items:
                break
            merge_coverage_items(batch_items)
            cases = [it.case for it in batch_items]
            cases_executed.extend(cases)
            outcomes, split_log, exec_stats = run_batches_recursive(
                cases,
                lambda batch: evaluate_batch_threadsafe(
                    batch,
                    cue_bin=cue_bin,
                    cuesmith_bin=cs_bin,
                    timeout=args.timeout,
                ),
                batch_size=len(cases),
            )
            split_log_all.extend(split_log)
            merge_exec(exec_stats)
            for out in outcomes:
                _accumulate_outcome(
                    out, stats, failures, accepted_signatures, accepted_families
                )
            if exhausted:
                break
        coverage["generated_attempts"] = stream.attempts
        coverage["seed_usage"] = dict(stream.seed_usage)
        stats["generated"] = stream.attempts
        stats["unique"] = len(cases_executed)
        target_reached = stats["official_accepted"] >= target
    else:
        requested = int(count_arg) if count_arg is not None and int(count_arg) > 0 else 100
        generated, cov = generate_cases(
            seeds,
            requested,
            generator=args.generator,
            max_attempts=int(args.max_attempts) if args.max_attempts and int(args.max_attempts) > 0 else None,
        )
        for k, v in cov.items():
            if k != "family_counts" and k != "signature_counts" and k != "seed_usage":
                coverage[k] = v
        coverage["family_counts"].update(cov.get("family_counts", {}))
        coverage["signature_counts"].update(cov.get("signature_counts", {}))
        coverage["seed_usage"] = dict(cov.get("seed_usage", {}))
        cases = [item.case for item in generated]
        cases_executed = list(cases)
        outcomes, split_log, exec_stats = run_batches_recursive(
            cases,
            lambda batch: evaluate_batch_threadsafe(
                batch,
                cue_bin=cue_bin,
                cuesmith_bin=cs_bin,
                timeout=args.timeout,
            ),
            batch_size=args.batch_size,
        )
        split_log_all = split_log
        merge_exec(exec_stats)
        for out in outcomes:
            _accumulate_outcome(
                out, stats, failures, accepted_signatures, accepted_families
            )
        stats["generated"] = int(coverage.get("generated_attempts", len(cases)))
        stats["unique"] = len(cases)
        target_reached = True

    coverage["accepted_structural_templates"] = len(accepted_signatures)
    coverage["accepted_families"] = sorted(accepted_families)
    coverage["accepted_family_count"] = len(accepted_families)

    shrunk_records: list[dict[str, Any]] = []
    shrink_limit = int(args.shrink_max_failures or 0)
    to_shrink = failures if shrink_limit <= 0 else failures[:shrink_limit]
    if args.shrink and to_shrink:
        for out in to_shrink:
            base_case = dict(out.case)
            base_files = {str(k): str(v) for k, v in (base_case.get("files") or {}).items()}
            target_name = "main.cue" if "main.cue" in base_files else next(
                (k for k in sorted(base_files) if k.endswith(".cue")), None
            )
            if target_name is None:
                shrunk_records.append(outcome_to_json_record(out, include_files=True))
                continue

            def evaluate_src(
                src: str,
                _base: dict[str, Any] = base_case,
                _t: str = target_name,
            ) -> CaseOutcome:
                cand = dict(_base)
                files_copy = dict(_base.get("files") or {})
                files_copy[_t] = src
                cand["files"] = files_copy
                return evaluate_case(
                    cand,
                    cue_bin=cue_bin,
                    cuesmith_bin=cs_bin,
                    timeout=args.timeout,
                )

            fp = outcome_fingerprint(out)
            sr = shrink_case(
                base_case,
                out.category,
                evaluate_src,
                max_steps=args.shrink_max_steps,
                original_fingerprint=fp,
            )
            out.shrink_steps = sr.steps
            if sr.changed:
                confirm = evaluate_src(sr.files[target_name])
                if confirm.category == out.category and outcome_fingerprint(confirm) == fp:
                    out.minimized_files = sr.files
                    out.shrink_revalidated = True
                else:
                    out.detail += (
                        " [shrink discarded: revalidation category/fingerprint mismatch]"
                    )
            shrunk_records.append(outcome_to_json_record(out, include_files=True))
        if len(to_shrink) < len(failures):
            for out in failures[len(to_shrink):]:
                shrunk_records.append(outcome_to_json_record(out, include_files=True))
    elif failures:
        shrunk_records.extend(failure_records_without_shrink(failures))

    elapsed = time.monotonic() - t0
    payload = {
        "schema_version": SCHEMA_VERSION,
        "tool": "random_differential.py",
        "generator_version": GENERATOR_VERSION,
        "mode": "random",
        "generator": args.generator,
        "seeds": seeds,
        "requested_count": count_arg,
        "target_official_accepted": target,
        "max_attempts": args.max_attempts,
        "timeout_seconds": args.timeout,
        "binaries": binary_payload,
        "stats": stats,
        "execution": exec_total,
        "structural_coverage": coverage,
        "batch_split_events": len(split_log_all),
        "batch_split_log": split_log_all[:100],
        "failures": shrunk_records,
        "elapsed_seconds": round(elapsed, 3),
    }
    if args.json_report:
        write_json_report(Path(args.json_report), payload)

    print(
        f"=== random_differential (seed(s)={seeds}, unique={stats['unique']}, "
        f"generated={stats['generated']}) ==="
    )
    print(
        "official accepted={official_accepted} rejected={official_rejected} "
        "both_success={both_success}".format(**stats)
    )
    print(
        "match={both_success_match} silent_wrong={silent_wrong} "
        "wrong_accept={wrong_accept} wrong_reject={wrong_reject} "
        "diagnostic_mismatch={diagnostic_mismatch} both_reject={both_reject}".format(**stats)
    )
    print(
        "host_io={host_io_error} timeout={timeout} crash={crash} "
        "runtime_fault={runtime_fault} unknown_reject={unknown_reject} "
        "flaky={flaky}".format(**stats)
    )
    print(
        "structural_templates={} accepted_templates={} families={} "
        "split_events={} case_attempts={} retries={} protocol_errors={}".format(
            coverage.get("structural_templates", 0),
            coverage.get("accepted_structural_templates", 0),
            len(coverage.get("family_counts", {})),
            len(split_log_all),
            exec_total["case_attempts"],
            exec_total["retries"],
            exec_total["protocol_errors"],
        )
    )
    for out in failures[:20]:
        print(f"FAIL [{out.category}] {out.id}: {out.detail}")
    if len(failures) > 20:
        print(f"... {len(failures) - 20} more failures; see JSON report")

    failed = bool(failures) or exec_total["protocol_errors"] > 0 or exec_total["flaky"] > 0
    if target > 0 and not target_reached:
        print(
            f"ERROR: only {stats['official_accepted']} official-accepted unique cases; "
            f"target={target}, generated_attempts={stats['generated']}, "
            f"max_attempts={args.max_attempts}",
            file=sys.stderr,
        )
        failed = True
    if args.min_official_accepted > 0 and stats["official_accepted"] < args.min_official_accepted:
        print(
            f"ERROR: official_accepted={stats['official_accepted']} "
            f"below --min-official-accepted={args.min_official_accepted}",
            file=sys.stderr,
        )
        failed = True
    return 1 if failed else 0


def run_regression(args: argparse.Namespace) -> int:
    manifest_path = Path(args.regression_manifest)
    expectation = args.expectation
    if expectation == "auto":
        expectation = "old-v034" if args.old_version else "fixed"
    require_baseline = not bool(getattr(args, "no_regression_baseline", False))
    cases = load_regression_manifest(manifest_path, require_baseline=require_baseline)
    cue_bin = str(Path(args.cue_bin).resolve()) if Path(args.cue_bin).exists() else str(args.cue_bin)
    cs_bin = str(Path(args.cuesmith_bin).resolve()) if Path(args.cuesmith_bin).exists() else str(args.cuesmith_bin)
    binary_payload = validate_binary_pair(
        cue_bin,
        cs_bin,
        args.timeout,
        expected_cue_version=args.expected_cue_version,
        expected_cuesmith_version=args.expected_cuesmith_version,
        expected_cue_sha256=args.expected_cue_sha256,
        expected_cuesmith_sha256=args.expected_cuesmith_sha256,
        require_old_v034=expectation == "old-v034",
    )

    t0 = time.monotonic()
    outcomes = [
        evaluate_case(
            case,
            cue_bin=cue_bin,
            cuesmith_bin=cs_bin,
            timeout=args.timeout,
        )
        for case in cases
    ]
    failures: list[dict[str, Any]] = []
    summary = {
        "total": len(cases),
        "official_expectation_ok": 0,
        "fixed_pass": 0,
        "old_expected_pass": 0,
        "old_required_failure_count": 0,
        "old_required_failure_observed": 0,
    }
    records: list[dict[str, Any]] = []
    for case, out in zip(cases, outcomes):
        rec = outcome_to_json_record(out)
        rec["expect"] = case["expect"]
        official_err = check_official_expectation(case, out)
        rec["official_expectation_error"] = official_err
        if official_err is None:
            summary["official_expectation_ok"] += 1
        else:
            failures.append({"id": out.id, "kind": "manifest_invalid", "detail": official_err})
            rec["category"] = CAT_MANIFEST_INVALID

        if expectation == "old-v034":
            expected_old = str(case.get("v034_expected", ""))
            must_fail = case.get("v034_must_fail") is True
            rec["v034_expected"] = expected_old
            rec["v034_must_fail"] = must_fail
            if must_fail:
                summary["old_required_failure_count"] += 1
            old_ok = out.category == expected_old
            if old_ok:
                rec["old_expectation_ok"] = True
                summary["old_expected_pass"] += 1
                if must_fail and out.category in OLD_FAILURE_CATEGORIES:
                    summary["old_required_failure_observed"] += 1
            else:
                rec["old_expectation_ok"] = False
                failures.append(
                    {
                        "id": out.id,
                        "kind": "old_v034_expectation_mismatch",
                        "detail": f"expected {expected_old!r}, got {out.category!r}",
                    }
                )
        elif expectation == "fixed":
            fixed_err = check_fixed_expectation(case, out)
            rec["fixed_expectation_error"] = fixed_err
            if fixed_err is None:
                summary["fixed_pass"] += 1
            else:
                failures.append(
                    {"id": out.id, "kind": "fixed_expectation_mismatch", "detail": fixed_err}
                )
        elif expectation == "official-only":
            pass
        else:
            raise SystemExit(f"unknown expectation mode: {expectation}")
        records.append(rec)

    elapsed = time.monotonic() - t0
    payload = {
        "schema_version": SCHEMA_VERSION,
        "tool": "random_differential.py",
        "generator_version": GENERATOR_VERSION,
        "mode": "regression",
        "expectation": expectation,
        "manifest": str(manifest_path),
        "baseline_required": require_baseline,
        "binaries": binary_payload,
        "summary": summary,
        "failures": failures,
        "results": records,
        "elapsed_seconds": round(elapsed, 3),
    }
    if args.json_report:
        write_json_report(Path(args.json_report), payload)

    print(f"=== regression manifest ({expectation}) total={len(cases)} ===")
    print(
        "official_expectation_ok={official_expectation_ok} fixed_pass={fixed_pass} "
        "old_expected_pass={old_expected_pass}".format(**summary)
    )
    if expectation == "old-v034":
        print(
            "old required failures observed={old_required_failure_observed}/"
            "{old_required_failure_count}".format(**summary)
        )
    for failure in failures[:30]:
        print(f"FAIL [{failure['kind']}] {failure['id']}: {failure['detail']}")
    if len(failures) > 30:
        print(f"... {len(failures) - 30} more failures; see JSON report")

    if expectation == "old-v034":
        # Anti-false-green proof: every flag-marked real defect must be
        # observed on v0.3.4, and a zero-failure manifest is never acceptable.
        if summary["old_required_failure_count"] <= 0:
            return 1
        if summary["old_required_failure_observed"] != summary["old_required_failure_count"]:
            return 1
        if summary["official_expectation_ok"] != len(cases):
            return 1
        return 0 if not failures else 1
    if expectation == "official-only":
        return 0 if summary["official_expectation_ok"] == len(cases) else 1
    return 0 if not failures else 1


# ---------------------------------------------------------------------------
# Self-test
# ---------------------------------------------------------------------------


def run_self_test() -> int:
    failures: list[str] = []
    checks = 0

    def check(name: str, cond: bool, detail: str = "") -> None:
        nonlocal checks
        checks += 1
        if not cond:
            failures.append(f"{name}: {detail}" if detail else name)

    def check_raises(
        name: str,
        fn: Callable[[], Any],
        *,
        exc_types: tuple[type[BaseException], ...] = (ValueError, SystemExit),
    ) -> None:
        try:
            fn()
        except exc_types:
            check(name, True)
        except Exception as exc:
            check(name, False, f"unexpected exception {type(exc).__name__}: {exc}")
        else:
            check(name, False, "did not raise")

    # Strict JSON equality and parsing.
    check("bool_ne_decimal_1", not json_equal_strict(True, Decimal("1")))
    check("bool_false_ne_0", not json_equal_strict(False, Decimal("0")))
    check("decimal_eq_scale", json_equal_strict(Decimal("1"), Decimal("1.0")))
    check(
        "decimal_exact_diff",
        not json_equal_strict(Decimal("0.10000000000000001"), Decimal("0.1")),
    )
    check(
        "object_order_ignored",
        json_equal_strict({"a": 1, "b": 2}, {"b": 2, "a": 1}),
    )
    check("missing_key_diff", not json_equal_strict({"a": 1}, {"a": 1, "b": 2}))
    check("list_order_matters", not json_equal_strict([1, 2], [2, 1]))
    check("bool_vs_number_diff", explain_json_diff(True, 1).startswith("$: bool/type"))
    for bad in ('{"x":1,"x":2}', '{"a":{"k":1,"k":2}}', "NaN", "Infinity"):
        rejected = False
        try:
            parse_json_strict(bad)
        except (ValueError, StrictJsonError):
            rejected = True
        check(f"strict_parse_rejects_{bad}", rejected)
    huge = parse_json_strict('{"n": ' + "9" * 5000 + "}")
    huge2 = parse_json_strict('{"n": ' + "9" * 4999 + "8" + "}")
    check("huge_decimal_equal", json_equal_strict(huge, huge))
    check("huge_decimal_diff", not json_equal_strict(huge, huge2))

    # Tool classification.
    def synthetic(
        rc: int,
        out: str = "",
        err: str = "",
        *,
        timeout: bool = False,
        decode_error: str | None = None,
    ) -> CmdResult:
        return CmdResult(
            ["fake"],
            rc,
            out,
            err,
            timed_out=timeout,
            decode_error=decode_error,
        )

    ok = classify_tool_result(synthetic(0, '{"x": 1}'))
    check("success_json", ok.status == "success" and json_equal_strict(ok.json_value, {"x": 1}))
    bad_json = classify_tool_result(synthetic(0, "not json"))
    check("invalid_json_runtime_fault", bad_json.status == CAT_RUNTIME_FAULT)
    dup_json = classify_tool_result(synthetic(0, '{"x":1,"x":2}'))
    check("duplicate_json_runtime_fault", dup_json.status == CAT_RUNTIME_FAULT)
    check("timeout_status", classify_tool_result(synthetic(-999, timeout=True)).status == CAT_TIMEOUT)
    check("crash_status", classify_tool_result(synthetic(7)).status == CAT_CRASH)
    check("exit2_host_io", classify_tool_result(synthetic(2)).status == CAT_HOST_IO)
    check(
        "unknown_flag_host_io",
        classify_tool_result(synthetic(1, err="unknown flag: --nope")).status == CAT_HOST_IO,
    )
    check(
        "exit1_empty_stderr_runtime_fault",
        classify_tool_result(synthetic(1, err="")).status == CAT_RUNTIME_FAULT,
    )
    for marker_index, marker in enumerate(
        (
            "panic: internal error",
            "Traceback (most recent call last): ...",
            "runtime fault",
            "fatal error: bad",
        )
    ):
        check(
            f"exit1_runtime_marker_{marker_index}",
            classify_tool_result(synthetic(1, err=marker)).status == CAT_RUNTIME_FAULT,
        )
    reject = classify_tool_result(synthetic(1, err="x: conflicting values 1 and 2\n"))
    check(
        "semantic_reject_conflict",
        reject.status == "semantic_reject"
        and reject.diagnostic is not None
        and reject.diagnostic.kind == DIAG_CONFLICT
        and reject.diagnostic.paths == ("x",),
    )
    undef = classify_tool_result(synthetic(1, err='u.y: reference "z" not found\n'))
    check(
        "semantic_reject_undefined",
        undef.status == "semantic_reject"
        and undef.diagnostic is not None
        and undef.diagnostic.kind == DIAG_UNDEFINED
        and undef.diagnostic.paths == ("u.y",),
    )
    incomplete = classify_tool_result(synthetic(1, err="u.x: incomplete value int\n"))
    check(
        "semantic_reject_incomplete",
        incomplete.status == "semantic_reject"
        and incomplete.diagnostic is not None
        and incomplete.diagnostic.kind == DIAG_INCOMPLETE,
    )
    cycle = classify_tool_result(synthetic(1, err="u.x: cycle error: self reference\n"))
    check(
        "semantic_reject_cycle",
        cycle.status == "semantic_reject"
        and cycle.diagnostic is not None
        and cycle.diagnostic.kind == DIAG_CYCLE,
    )
    resource = classify_tool_result(
        synthetic(1, err="resource limit exceeded: max_eval_steps\n")
    )
    check(
        "semantic_reject_resource",
        resource.status == "semantic_reject"
        and resource.diagnostic is not None
        and resource.diagnostic.kind == DIAG_RESOURCE,
    )
    syntax = classify_tool_result(synthetic(1, err="syntax error: unexpected token\n"))
    check(
        "semantic_reject_syntax",
        syntax.status == "semantic_reject"
        and syntax.diagnostic is not None
        and syntax.diagnostic.kind == DIAG_SYNTAX,
    )
    unknown = classify_tool_result(synthetic(1, err="something odd happened\n"))
    check(
        "unknown_reject_quarantined",
        unknown.status == CAT_UNKNOWN_REJECT
        and unknown.diagnostic is not None
        and unknown.diagnostic.kind == DIAG_UNKNOWN,
    )
    check(
        "diagnostic_path_exact_match",
        extract_diagnostic_paths("u.y: conflicting values 1 and 2\n") == ("u.y",)
        and stderr_has_expected_paths("u.y: conflict\n", ["u.y"])
        and not stderr_has_expected_paths("u.y: conflict\n", ["u"])
        and not stderr_has_expected_paths("runtime fault\n", ["u"]),
    )

    # R2 B3: per-diagnostic path/kind association (no cross-borrowing).
    def error_outcome_for(stderr: str) -> CaseOutcome:
        diagnostic = classify_diagnostic(stderr)
        return CaseOutcome(
            id="mixed",
            family="test",
            category=CAT_BOTH_REJECT,
            detail="fake",
            official=ToolOutcome(
                status="semantic_reject", stderr=stderr, diagnostic=diagnostic
            ),
            cuesmith=ToolOutcome(
                status="semantic_reject", stderr=stderr, diagnostic=diagnostic
            ),
        )

    mixed_stderr = "u.y: incomplete value int\nv: undefined reference missing\n"
    mixed_diag = classify_diagnostic(mixed_stderr)
    mixed_case = {
        "id": "mixed",
        "expect": "error",
        "expected_error_kind": DIAG_UNDEFINED,
        "expected_error_paths": ["u.y"],
    }
    mixed_out = error_outcome_for(mixed_stderr)
    check(
        "diagnostic_per_entry_path_kind_associated",
        [(e.path, e.kind) for e in mixed_diag.entries]
        == [("u.y", DIAG_INCOMPLETE), ("v", DIAG_UNDEFINED)]
        and check_official_expectation(mixed_case, mixed_out) is not None
        and check_fixed_expectation(mixed_case, mixed_out) is not None,
        repr((mixed_diag.entries, check_official_expectation(mixed_case, mixed_out))),
    )
    resource_mixed_out = error_outcome_for(
        "u.y: undefined reference missing\nv: resource limit exceeded\n"
    )
    check(
        "diagnostic_resource_limit_not_masked",
        check_official_expectation(mixed_case, resource_mixed_out) is not None
        and check_fixed_expectation(mixed_case, resource_mixed_out) is not None,
    )
    multi_ok_case = {
        "id": "multi",
        "expect": "error",
        "expected_error_kind": DIAG_INCOMPLETE,
        "expected_error_paths": ["u.x", "u.y"],
    }
    multi_ok_out = error_outcome_for(
        "u.x: incomplete value int\nu.y: incomplete value int\n"
    )
    check(
        "diagnostic_multi_path_same_kind_ok",
        check_official_expectation(multi_ok_case, multi_ok_out) is None
        and check_fixed_expectation(multi_ok_case, multi_ok_out) is None,
    )
    official_multiline = (
        "u.y: conflicting values 2 and 3:\n"
        "    .\\main.cue:3:8\n"
        "    .\\main.cue:6:4\n"
    )
    official_multiline_diag = classify_diagnostic(official_multiline)
    conflict_case = {
        "id": "conflict",
        "expect": "error",
        "expected_error_kind": DIAG_CONFLICT,
        "expected_error_paths": ["u.y"],
    }
    check(
        "diagnostic_official_multiline_ok",
        [(e.path, e.kind) for e in official_multiline_diag.entries]
        == [("u.y", DIAG_CONFLICT)]
        and check_official_expectation(conflict_case, error_outcome_for(official_multiline)) is None,
    )
    prefixed_stderr = "main.cue: u.y: conflicting values 1 and 2\n"
    prefixed_diag = classify_diagnostic(prefixed_stderr)
    check(
        "diagnostic_cuesmith_file_prefix_path",
        [(e.path, e.kind) for e in prefixed_diag.entries]
        == [("u.y", DIAG_CONFLICT)]
        and check_fixed_expectation(conflict_case, error_outcome_for(prefixed_stderr)) is None,
    )

    # Pair classification.
    good = ToolOutcome(status="success", json_value={"u": {"x": 2}})
    good_same = ToolOutcome(status="success", json_value={"u": {"x": 2}})
    good_diff = ToolOutcome(status="success", json_value={"u": {"x": 1}})
    rej_conflict = ToolOutcome(
        status="semantic_reject",
        diagnostic=DiagnosticInfo(kind=DIAG_CONFLICT, paths=("u.y",)),
    )
    rej_cycle = ToolOutcome(
        status="semantic_reject",
        diagnostic=DiagnosticInfo(kind=DIAG_CYCLE),
    )
    check("pair_match", classify_pair(good, good_same)[0] == CAT_MATCH)
    check("pair_silent", classify_pair(good, good_diff)[0] == CAT_SILENT)
    check("pair_wrong_accept", classify_pair(rej_conflict, good)[0] == CAT_WRONG_ACCEPT)
    check("pair_wrong_reject", classify_pair(good, rej_conflict)[0] == CAT_WRONG_REJECT)
    both_rej = classify_pair(rej_conflict, rej_conflict)
    check(
        "pair_both_reject_not_match",
        both_rej[0] == CAT_BOTH_REJECT and bool(both_rej[1]),
    )
    diag_mismatch = classify_pair(rej_conflict, rej_cycle)
    check(
        "pair_diagnostic_mismatch",
        diag_mismatch[0] == CAT_DIAGNOSTIC_MISMATCH and "ValueConflict" in diag_mismatch[1],
    )
    check("pair_timeout", classify_pair(good, ToolOutcome(status=CAT_TIMEOUT))[0] == CAT_TIMEOUT)

    # Recursive batch driver must preserve first outcomes (including failures).
    def outcome_for(cid: str, cat: str = CAT_MATCH) -> CaseOutcome:
        if cat == CAT_MATCH:
            official = ToolOutcome(status="success", json_value={"x": 1})
            cuesmith = ToolOutcome(status="success", json_value={"x": 1})
            detail = "match"
        elif cat == CAT_SILENT:
            official = ToolOutcome(status="success", json_value={"x": 1})
            cuesmith = ToolOutcome(status="success", json_value={"x": 2})
            detail = "$: number mismatch"
        else:
            official = ToolOutcome(status=cat, detail=cat)
            cuesmith = ToolOutcome(status=cat, detail=cat)
            detail = cat
        return CaseOutcome(
            id=cid,
            family="test",
            category=cat,
            detail=detail,
            official=official,
            cuesmith=cuesmith,
        )

    # First-run timeout/crash/silent/runtime failure must never be washed out by
    # a retry that would have succeeded.
    retry_calls: list[list[str]] = []

    def timeout_then_success(batch: Sequence[dict[str, Any]]) -> list[CaseOutcome]:
        ids = [str(c["id"]) for c in batch]
        retry_calls.append(ids)
        if len(retry_calls) == 1:
            return [outcome_for(cid, CAT_TIMEOUT) for cid in ids]
        return [outcome_for(cid, CAT_MATCH) for cid in ids]

    timeout_cases = [{"id": "t1"}, {"id": "t2"}]
    outcomes, splits, stats = run_batches_recursive(
        timeout_cases, timeout_then_success, batch_size=2
    )
    check(
        "first_timeout_preserved_not_washed",
        [o.category for o in outcomes] == [CAT_TIMEOUT, CAT_TIMEOUT]
        and len(retry_calls) == 1
        and stats["retries"] == 0
        and stats["case_attempts"] == 2
        and not splits,
        repr(([o.category for o in outcomes], retry_calls, stats, splits)),
    )

    # Batch worker must preserve prior outcomes when a later case raises,
    # converting only the raising case to runtime_fault without re-running.
    real_evaluate_case = globals()["evaluate_case"]
    joint_calls = {"A": 0, "B": 0}

    def fake_case_eval(case, *, cue_bin, cuesmith_bin, timeout):
        cid = str(case["id"])
        joint_calls[cid] += 1
        if cid == "A":
            if joint_calls[cid] == 1:
                return outcome_for("A", CAT_TIMEOUT)
            return outcome_for("A", CAT_MATCH)
        if joint_calls[cid] == 1:
            raise OSError("simulated case failure")
        return outcome_for("B", CAT_MATCH)

    globals()["evaluate_case"] = fake_case_eval
    try:
        joint_outcomes, joint_splits, joint_stats = run_batches_recursive(
            [{"id": "A"}, {"id": "B"}],
            lambda batch: evaluate_batch_threadsafe(
                batch, cue_bin="fake-cue", cuesmith_bin="fake-cs", timeout=1.0
            ),
            batch_size=2,
        )
    finally:
        globals()["evaluate_case"] = real_evaluate_case
    joint_by_id = {o.id: o for o in joint_outcomes}
    check(
        "batch_case_exception_preserves_prior_timeout",
        [o.category for o in joint_outcomes] == [CAT_TIMEOUT, CAT_RUNTIME_FAULT]
        and joint_by_id["A"].category == CAT_TIMEOUT
        and joint_by_id["B"].category == CAT_RUNTIME_FAULT
        and joint_calls == {"A": 1, "B": 1}
        and joint_stats["case_attempts"] == 2
        and joint_stats["retries"] == 0
        and not joint_splits,
        repr(([o.category for o in joint_outcomes], joint_calls, joint_stats, joint_splits)),
    )

    failure_cats = {
        "t": CAT_TIMEOUT,
        "s": CAT_SILENT,
        "c": CAT_CRASH,
        "r": CAT_RUNTIME_FAULT,
        "ok": CAT_MATCH,
    }
    failure_calls: list[list[str]] = []

    def mixed_failure_batch(batch: Sequence[dict[str, Any]]) -> list[CaseOutcome]:
        ids = [str(c["id"]) for c in batch]
        failure_calls.append(ids)
        return [outcome_for(cid, failure_cats[cid]) for cid in ids]

    mixed_cases = [{"id": cid} for cid in ("t", "s", "c", "r", "ok")]
    outcomes, splits, stats = run_batches_recursive(
        mixed_cases, mixed_failure_batch, batch_size=8
    )
    check(
        "first_failures_preserved_in_batch",
        [o.category for o in outcomes]
        == [CAT_TIMEOUT, CAT_SILENT, CAT_CRASH, CAT_RUNTIME_FAULT, CAT_MATCH]
        and len(failure_calls) == 1
        and stats["retries"] == 0
        and not splits,
        repr(([o.category for o in outcomes], failure_calls, stats, splits)),
    )

    # Missing results split and retry only the missing case.
    missing_calls: list[list[str]] = []

    def missing_then_ok(batch: Sequence[dict[str, Any]]) -> list[CaseOutcome]:
        ids = [str(c["id"]) for c in batch]
        missing_calls.append(ids)
        if ids == ["a", "b"]:
            return [outcome_for("a", CAT_MATCH)]
        return [outcome_for(cid, CAT_MATCH) for cid in ids]

    outcomes, splits, stats = run_batches_recursive(
        [{"id": "a"}, {"id": "b"}], missing_then_ok, batch_size=2
    )
    check(
        "missing_result_split_retry",
        [o.id for o in outcomes] == ["a", "b"]
        and all(o.category == CAT_MATCH for o in outcomes)
        and missing_calls == [["a", "b"], ["b"]]
        and stats["case_attempts"] == 3,
        repr((missing_calls, stats)),
    )

    # Same outcome count but wrong IDs is a protocol error, never a pass.
    wrong_id_calls: list[list[str]] = []

    def wrong_ids_batch(batch: Sequence[dict[str, Any]]) -> list[CaseOutcome]:
        ids = [str(c["id"]) for c in batch]
        wrong_id_calls.append(ids)
        if ids == ["a", "b"]:
            return [outcome_for("a", CAT_MATCH), outcome_for("x", CAT_MATCH)]
        return [outcome_for("x", CAT_MATCH)]

    outcomes, splits, stats = run_batches_recursive(
        [{"id": "a"}, {"id": "b"}],
        wrong_ids_batch,
        batch_size=2,
        max_depth=2,
    )
    by_id = {o.id: o for o in outcomes}
    check(
        "wrong_ids_protocol_error_not_skipped",
        sorted(by_id) == ["a", "b"]
        and by_id["a"].category == CAT_MATCH
        and by_id["b"].category == CAT_RUNTIME_FAULT
        and stats["protocol_errors"] >= 1
        and "x" not in by_id,
        repr((sorted(by_id), [(o.id, o.category) for o in outcomes], stats)),
    )

    # A singleton harness exception must still produce a reported runtime_fault
    # outcome, never silently disappear.
    def raising_batch(batch: Sequence[dict[str, Any]]) -> list[CaseOutcome]:
        raise RuntimeError("singleton boom")

    boom_outcomes, _, boom_stats = run_batches_recursive(
        [{"id": "boom"}], raising_batch, batch_size=1
    )
    check(
        "singleton_exception_reported_not_skipped",
        len(boom_outcomes) == 1
        and boom_outcomes[0].id == "boom"
        and boom_outcomes[0].category == CAT_RUNTIME_FAULT
        and boom_stats["case_attempts"] == 1,
    )

    # Conflicting duplicate outcomes for the same id indicate flakiness.
    def duplicate_disagree_batch(batch: Sequence[dict[str, Any]]) -> list[CaseOutcome]:
        return [outcome_for("f", CAT_MATCH), outcome_for("f", CAT_SILENT)]

    flaky_outcomes, _, flaky_stats = run_batches_recursive(
        [{"id": "f"}], duplicate_disagree_batch, batch_size=1
    )
    check(
        "flaky_duplicate_outcome_detected",
        len(flaky_outcomes) == 1
        and flaky_outcomes[0].category == CAT_FLAKY
        and flaky_stats["flaky"] == 1
        and flaky_stats["protocol_errors"] >= 1,
        repr(([o.category for o in flaky_outcomes], flaky_stats)),
    )

    # Shrink preserves category and fingerprint and removes noise lines.
    def fake_eval(src: str) -> CaseOutcome:
        if "BAD" in src:
            return CaseOutcome(
                id="shrink",
                family="test",
                category=CAT_WRONG_ACCEPT,
                detail="fake",
                official=ToolOutcome(
                    status="semantic_reject",
                    diagnostic=DiagnosticInfo(kind=DIAG_CONFLICT),
                ),
                cuesmith=ToolOutcome(status="success", json_value={"x": 1}),
            )
        return CaseOutcome(
            id="shrink",
            family="test",
            category=CAT_MATCH,
            detail="fake",
            official=ToolOutcome(status="success", json_value={"x": 1}),
            cuesmith=ToolOutcome(status="success", json_value={"x": 1}),
        )

    shrink_src = "noise1: 1\nnoise2: 2\nBAD: 3\nnoise3: 4\n"
    fp = outcome_fingerprint(fake_eval(shrink_src))
    sr = shrink_case(
        {"id": "shrink", "files": {"main.cue": shrink_src}},
        CAT_WRONG_ACCEPT,
        fake_eval,
        max_steps=40,
        original_fingerprint=fp,
    )
    check("shrink_changed", sr.changed)
    check("shrink_preserves_category", fake_eval(sr.files["main.cue"]).category == CAT_WRONG_ACCEPT)
    check("shrink_preserves_fingerprint", outcome_fingerprint(fake_eval(sr.files["main.cue"])) == fp)
    check("shrink_removed_noise", "noise1" not in sr.files["main.cue"] and "noise3" not in sr.files["main.cue"])
    check("shrink_nonzero_steps", sr.steps > 0)

    one_line_src = "BAD: 9\n"
    fp_one = outcome_fingerprint(fake_eval(one_line_src))
    sr_one = shrink_case(
        {"id": "shrink-one", "files": {"main.cue": one_line_src}},
        CAT_WRONG_ACCEPT,
        fake_eval,
        max_steps=20,
        original_fingerprint=fp_one,
    )
    check(
        "shrink_one_line_literal_simplified",
        sr_one.changed
        and "BAD" in sr_one.files["main.cue"]
        and "9" not in sr_one.files["main.cue"]
        and outcome_fingerprint(fake_eval(sr_one.files["main.cue"])) == fp_one,
        repr(sr_one),
    )

    # Generator determinism, uniqueness, metadata, families, structure.
    all_families = (
        "default_dep",
        "multi_instance",
        "repeated_decl",
        "if_cond",
        "if_order",
        "dynamic_label",
        "for_comp",
        "disjunction",
        "pattern",
        "embed_quoted",
        "let_alias",
        "nested",
        "numeric_unicode",
        "list_nested",
        "optional_required",
        "closure",
        "independent",
        "multi_file",
        "cross_module",
    )
    gen_a, cov_a = generate_cases([341216], 96, generator="all")
    gen_b, cov_b = generate_cases([341216], 96, generator="all")
    files_a = [x.case["files"] for x in gen_a]
    files_b = [x.case["files"] for x in gen_b]
    check("generator_deterministic", files_a == files_b and cov_a == cov_b)
    check("generator_unique", len({json.dumps(f, sort_keys=True) for f in files_a}) == 96)
    check(
        "generator_has_all_families",
        len(cov_a["family_counts"]) == len(all_families)
        and all(fam in cov_a["family_counts"] for fam in all_families),
        repr(cov_a["family_counts"]),
    )
    check(
        "generator_signature_provided",
        all(
            isinstance(x.signature, str)
            and bool(x.signature)
            and x.case.get("structure_signature") == x.signature
            and x.case.get("seed") == 341216
            and isinstance(x.case.get("generator_index"), int)
            for x in gen_a
        ),
    )
    check(
        "generator_structural_coverage",
        cov_a["structural_templates"] == len({x.signature for x in gen_a})
        and cov_a["structural_templates"] >= 40,
        str(cov_a["structural_templates"]),
    )
    by_family = {item.family: item for item in gen_a}
    check(
        "generator_multi_file_mode",
        by_family["multi_file"].case.get("mode") == "multi_file"
        and by_family["multi_file"].case.get("inputs") == ["main.cue", "schema.cue"]
        and set(by_family["multi_file"].case["files"]) == {"main.cue", "schema.cue"},
    )
    check(
        "generator_cross_module_mode",
        by_family["cross_module"].case.get("mode") == "package_dir"
        and by_family["cross_module"].case.get("inputs") == ["app"]
        and "cue.mod/module.cue" in by_family["cross_module"].case["files"],
    )

    # Bulk generation capacity/uniqueness regression guard (100k is verified
    # separately by the Batch 1 capacity proof; 2000 keeps self-test fast).
    bulk_cases, bulk_cov = generate_cases([341216, 42, 7], 2000, generator="all")
    bulk_fps = {json.dumps(x.case["files"], sort_keys=True) for x in bulk_cases}
    check(
        "generator_bulk_unique",
        len(bulk_cases) == 2000 and len(bulk_fps) == 2000,
        f"{len(bulk_cases)}/{len(bulk_fps)}",
    )
    check(
        "generator_bulk_bounded_attempts",
        bulk_cov["generated_attempts"] <= 2000 * 3,
        str(bulk_cov["generated_attempts"]),
    )
    check(
        "generator_bulk_seed_usage",
        set(bulk_cov["seed_usage"]) == {"341216", "42", "7"},
        repr(bulk_cov["seed_usage"]),
    )

    # Manifest expectation helpers on synthetic outcomes.
    err_stderr = "u.y: conflicting values 1 and 2\n"
    err_case = {
        "id": "err",
        "expect": "error",
        "expected_error_kind": DIAG_CONFLICT,
        "expected_error_paths": ["u.y"],
        "expected_error_substrings": ["conflicting values"],
    }
    err_out = CaseOutcome(
        id="err",
        family="test",
        category=CAT_BOTH_REJECT,
        detail="fake",
        official=ToolOutcome(
            status="semantic_reject",
            stderr=err_stderr,
            diagnostic=classify_diagnostic(err_stderr),
        ),
        cuesmith=ToolOutcome(
            status="semantic_reject",
            stderr=err_stderr,
            diagnostic=classify_diagnostic(err_stderr),
        ),
    )
    check("manifest_official_error_ok", check_official_expectation(err_case, err_out) is None)
    check("manifest_fixed_error_ok", check_fixed_expectation(err_case, err_out) is None)
    bad_fixed_out = CaseOutcome(
        id="err",
        family="test",
        category=CAT_WRONG_ACCEPT,
        detail="fake",
        official=err_out.official,
        cuesmith=ToolOutcome(status="success", json_value={}),
    )
    check("manifest_fixed_wrong_accept_fails", check_fixed_expectation(err_case, bad_fixed_out) is not None)
    wrong_kind_case = dict(err_case, expected_error_kind=DIAG_CYCLE)
    check(
        "manifest_error_kind_mismatch_fails",
        check_official_expectation(wrong_kind_case, err_out) is not None
        and check_fixed_expectation(wrong_kind_case, err_out) is not None,
    )
    wrong_path_case = dict(err_case, expected_error_paths=["u"])
    check(
        "manifest_error_path_exact_fails_on_substring",
        check_official_expectation(wrong_path_case, err_out) is not None
        and check_fixed_expectation(wrong_path_case, err_out) is not None,
    )
    wrong_sub_case = dict(err_case, expected_error_substrings=["not there"])
    check(
        "manifest_error_substring_mismatch_fails",
        check_official_expectation(wrong_sub_case, err_out) is not None,
    )
    runtime_err_out = CaseOutcome(
        id="err",
        family="test",
        category=CAT_RUNTIME_FAULT,
        detail="fake",
        official=ToolOutcome(status=CAT_RUNTIME_FAULT, stderr="runtime fault\n"),
        cuesmith=ToolOutcome(status=CAT_RUNTIME_FAULT, stderr="runtime fault\n"),
    )
    check(
        "manifest_runtime_fault_not_semantic_reject",
        check_official_expectation(err_case, runtime_err_out) is not None,
    )

    # Strict manifest contract validation.
    good_entry: dict[str, Any] = {
        "id": "case1",
        "files": {"main.cue": "u: 1\n"},
        "expect": "ok",
        "expected_json": {"u": 1},
        "v034_expected": CAT_MATCH,
        "v034_must_fail": False,
    }
    err_entry: dict[str, Any] = {
        "id": "case2",
        "files": {"main.cue": "u: 1 & 2\n"},
        "expect": "error",
        "expected_error_kind": DIAG_CONFLICT,
        "expected_error_paths": ["u"],
        "v034_expected": CAT_WRONG_ACCEPT,
        "v034_must_fail": True,
    }
    check(
        "manifest_valid_entries",
        len(validate_regression_manifest([good_entry, err_entry])) == 2,
    )
    check_raises(
        "manifest_empty_rejected",
        lambda: validate_regression_manifest([]),
    )
    check_raises(
        "manifest_duplicate_id_rejected",
        lambda: validate_regression_manifest([good_entry, dict(good_entry)]),
    )
    check_raises(
        "manifest_missing_expected_error_kind_rejected",
        lambda: validate_regression_manifest(
            [{k: v for k, v in err_entry.items() if k != "expected_error_kind"}]
        ),
    )
    check_raises(
        "manifest_unknown_expected_error_kind_rejected",
        lambda: validate_regression_manifest(
            [dict(err_entry, expected_error_kind=DIAG_UNKNOWN)]
        ),
    )
    check_raises(
        "manifest_must_fail_inconsistent_rejected",
        lambda: validate_regression_manifest(
            [dict(good_entry, v034_expected=CAT_SILENT, v034_must_fail=False)]
        ),
    )
    check_raises(
        "manifest_must_fail_non_bool_rejected",
        lambda: validate_regression_manifest([dict(good_entry, v034_must_fail=1)]),
    )
    check_raises(
        "manifest_baseline_ids_enforced",
        lambda: validate_regression_manifest([good_entry], require_baseline=True),
    )
    check_raises(
        "manifest_error_paths_type_rejected",
        lambda: validate_regression_manifest(
            [dict(err_entry, expected_error_paths="u")]
        ),
    )
    check_raises(
        "manifest_error_substrings_type_rejected",
        lambda: validate_regression_manifest(
            [dict(err_entry, expected_error_substrings="conflict")]
        ),
    )
    check_raises(
        "manifest_non_string_file_content_rejected",
        lambda: validate_regression_manifest(
            [dict(good_entry, files={"main.cue": 5})]
        ),
    )
    check_raises(
        "manifest_unsafe_path_rejected",
        lambda: validate_regression_manifest(
            [dict(good_entry, files={"../escape.cue": "u: 1\n"})]
        ),
    )

    manifest_path = Path(__file__).resolve().parent.parent / "testdata/regression/v035_phase1.json"
    if manifest_path.is_file():
        real_cases = load_regression_manifest(manifest_path, require_baseline=True)
        real_ids = {str(x["id"]) for x in real_cases}
        real_failure_ids = {
            str(x["id"]) for x in real_cases if x.get("v034_must_fail") is True
        }
        check(
            "manifest_real_baseline_valid",
            len(real_cases) >= len(BASELINE_REQUIRED_IDS)
            and BASELINE_REQUIRED_IDS.issubset(real_ids)
            and BASELINE_REQUIRED_FAILURE_IDS.issubset(real_failure_ids)
            and len(real_failure_ids) > 0,
            f"cases={len(real_cases)} failures={len(real_failure_ids)}",
        )
    else:
        check("manifest_real_file_present", False, str(manifest_path))

    # Input mode/path contract: single, explicit multi-file, package_dir.
    check(
        "input_single_inferred",
        _case_input_spec({"files": {"main.cue": "u: 1\n"}}) == ("single", ["main.cue"]),
    )
    check(
        "input_single_subdir_inferred",
        _case_input_spec({"files": {"sub/main.cue": "u: 1\n"}})
        == ("single", ["sub/main.cue"]),
    )
    check_raises(
        "input_multi_without_mode_rejected",
        lambda: _case_input_spec(
            {"files": {"main.cue": "u: 1\n", "schema.cue": "v: 2\n"}}
        ),
    )
    check(
        "input_multi_explicit_ok",
        _case_input_spec(
            {
                "files": {"main.cue": "u: 1\n", "schema.cue": "v: 2\n"},
                "mode": "multi_file",
                "inputs": ["schema.cue", "main.cue"],
            }
        )
        == ("multi_file", ["schema.cue", "main.cue"]),
    )
    check_raises(
        "input_multi_omitted_file_rejected",
        lambda: _case_input_spec(
            {
                "files": {"main.cue": "u: 1\n", "schema.cue": "v: 2\n"},
                "mode": "multi_file",
                "inputs": ["main.cue"],
            }
        ),
    )
    check_raises(
        "input_multi_duplicate_rejected",
        lambda: _case_input_spec(
            {
                "files": {"main.cue": "u: 1\n", "schema.cue": "v: 2\n"},
                "mode": "multi_file",
                "inputs": ["main.cue", "main.cue", "schema.cue"],
            }
        ),
    )
    check_raises(
        "input_multi_non_cue_rejected",
        lambda: _case_input_spec(
            {
                "files": {"main.cue": "u: 1\n", "notes.txt": "x"},
                "mode": "multi_file",
                "inputs": ["main.cue", "notes.txt"],
            }
        ),
    )
    check(
        "input_package_dir_ok",
        _case_input_spec(
            {
                "files": {
                    "app/main.cue": "package app\n",
                    "cue.mod/module.cue": 'module: "example.com/m@v0"\n',
                },
                "mode": "package_dir",
                "inputs": ["app"],
            }
        )
        == ("package_dir", ["app"]),
    )
    check(
        "input_package_dir_dot_ok",
        _case_input_spec(
            {
                "files": {"main.cue": "u: 1\n"},
                "mode": "package_dir",
                "inputs": ["."],
            }
        )
        == ("package_dir", ["."]),
    )
    check_raises(
        "input_package_dir_missing_rejected",
        lambda: _case_input_spec(
            {
                "files": {"app/main.cue": "package app\n"},
                "mode": "package_dir",
                "inputs": ["other"],
            }
        ),
    )
    check_raises(
        "input_package_dir_file_rejected",
        lambda: _case_input_spec(
            {
                "files": {"app/main.cue": "package app\n"},
                "mode": "package_dir",
                "inputs": ["app/main.cue"],
            }
        ),
    )
    check_raises(
        "input_option_like_file_rejected",
        lambda: _case_input_spec(
            {"files": {"-x.cue": "u: 1\n"}}
        ),
    )
    check_raises(
        "input_option_like_explicit_rejected",
        lambda: _case_input_spec(
            {
                "files": {"main.cue": "u: 1\n"},
                "mode": "single",
                "inputs": ["-n"],
            }
        ),
    )
    for bad_path in (
        "../escape.cue",
        "/abs.cue",
        "C:/abs.cue",
        "C:relative.cue",
        "\\\\server\\share\\x.cue",
        "a\\b.cue",
        "-dash.cue",
        "con.cue",
        "dir/../x.cue",
        "./dot.cue",
        "a//b.cue",
        "a./b.cue",
        "trailing.cue ",
        "nul.cue",
        "bad\x01.cue",
    ):
        check_raises(
            f"input_unsafe_path_{bad_path!r}",
            lambda bad_path=bad_path: _normalize_case_rel_path(bad_path),
        )

    with tempfile.TemporaryDirectory(prefix="rdiff-selftest-") as td:
        rootp = Path(td)
        _write_case_files(
            rootp,
            {
                "sub/main.cue": "u: 1\n",
                "cue.mod/module.cue": 'module: "example.com/m@v0"\n',
            },
        )
        check(
            "write_case_files_layout",
            (rootp / "sub/main.cue").is_file()
            and (rootp / "cue.mod/module.cue").is_file(),
        )
        check_raises(
            "write_case_files_escape_rejected",
            lambda: _write_case_files(rootp, {"../escape.cue": "x"}),
        )
        check_raises(
            "write_case_files_casefold_collision_rejected",
            lambda: _write_case_files(rootp, {"A.cue": "x", "a.cue": "y"}),
        )

    # Non-shrink failure reporting helper includes every failure record.
    no_shrink_out = outcome_for("nf", CAT_SILENT)
    no_shrink_out.case = {"files": {"main.cue": "u: 1\n"}}
    no_shrink_records = failure_records_without_shrink([no_shrink_out])
    check(
        "report_failures_without_shrink",
        len(no_shrink_records) == 1
        and no_shrink_records[0]["id"] == "nf"
        and no_shrink_records[0]["category"] == CAT_SILENT
        and "files" in no_shrink_records[0],
    )

    # JSON report keeps Decimal precision and rejects NaN.
    with tempfile.TemporaryDirectory(prefix="rdiff-report-") as td:
        report_path = Path(td) / "report.json"
        exact_decimal = Decimal("0.12345678901234567891")
        write_json_report(
            report_path,
            {
                "decimal": exact_decimal,
                "long_integer": Decimal("9" * 80),
                "stdout_preserved": '{"n":"' + "x" * 100 + '"}',
            },
        )
        report_text = report_path.read_text(encoding="utf-8")
        parsed_report = parse_json_strict(report_text)
        check(
            "json_report_decimal_preserved",
            "0.12345678901234567891" in report_text
            and parsed_report["decimal"] == "0.12345678901234567891"
            and parsed_report["long_integer"] == "9" * 80,
        )
        check_raises(
            "json_report_nan_rejected",
            lambda: write_json_report(Path(td) / "nan.json", {"x": float("nan")}),
            exc_types=(ValueError,),
        )

    # Binary identity helper sanity (actual binaries are validated by drivers).
    check(
        "sha256_prefix_helper",
        _sha256_matches("abcdef0123", "abc")
        and _sha256_matches("abc", "abc")
        and not _sha256_matches("abc", "abd"),
    )
    with tempfile.TemporaryDirectory(prefix="rdiff-bin-") as td:
        same_a = Path(td) / "a.exe"
        same_b = Path(td) / "b.exe"
        same_a.write_bytes(b"identical-binary-content")
        same_b.write_bytes(b"identical-binary-content")
        check_raises(
            "binary_same_content_rejected",
            lambda: validate_binary_pair(str(same_a), str(same_b), 1.0),
            exc_types=(SystemExit,),
        )

    if failures:
        print("SELF-TEST FAILED:")
        for f in failures:
            print(f"  - {f}")
        return 1
    print(f"SELF-TEST PASSED: {checks} checks ({GENERATOR_VERSION})")
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Random/fixed differential harness for CueSmith vs official cue (stdlib only)."
    )
    parser.add_argument("--cuesmith-bin", default=None, help="Path to cuesmith binary")
    parser.add_argument("--cue-bin", default=None, help="Path to official cue binary")
    parser.add_argument("--seed", action="append", type=int, default=None, help="Random seed (repeatable; default 341216)")
    parser.add_argument(
        "--count",
        type=int,
        default=None,
        help="Number of unique generated cases (default 100 unless target-official-accepted is used)",
    )
    parser.add_argument(
        "--generator",
        choices=("all", "targeted", "independent", "multi_file", "cross_module"),
        default="all",
    )
    parser.add_argument("--timeout", type=float, default=15.0, help="Per-command timeout seconds (default 15)")
    parser.add_argument("--batch-size", type=int, default=64, help="Batch size for recursive isolation (default 64)")
    parser.add_argument("--target-official-accepted", type=int, default=0)
    parser.add_argument(
        "--max-attempts",
        type=int,
        default=0,
        help="Upper bound on generated attempts for target/random runs (0 = derived default)",
    )
    parser.add_argument("--shrink", action="store_true", help="Shrink failing cases preserving category+fingerprint")
    parser.add_argument("--shrink-max-steps", type=int, default=120)
    parser.add_argument(
        "--shrink-max-failures",
        type=int,
        default=0,
        help="Shrink at most N failures (0 = all)",
    )
    parser.add_argument("--json-report", default=None, help="Write JSON summary report to this path")
    parser.add_argument("--min-official-accepted", type=int, default=0)
    parser.add_argument("--expected-cue-version", default="v0.12.1")
    parser.add_argument("--expected-cuesmith-version", default=None)
    parser.add_argument("--expected-cue-sha256", default=None)
    parser.add_argument("--expected-cuesmith-sha256", default=None)
    parser.add_argument(
        "--no-regression-baseline",
        action="store_true",
        help="Allow a custom regression manifest without the frozen baseline ID set",
    )
    parser.add_argument("--self-test", action="store_true", help="Run internal unit tests and exit")
    parser.add_argument(
        "--regression-manifest",
        default=None,
        help="Run fixed regression manifest JSON instead of random generation",
    )
    parser.add_argument(
        "--expectation",
        choices=("auto", "old-v034", "fixed", "official-only"),
        default="auto",
        help="Regression expectation mode (default: old-v034 if --old-version else fixed)",
    )
    parser.add_argument(
        "--old-version",
        action="store_true",
        help="Alias for --expectation old-v034 (anti-false-green proof)",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.self_test:
        return run_self_test()
    if args.regression_manifest:
        return run_regression(args)
    if not args.cue_bin or not args.cuesmith_bin:
        parser.error("--cue-bin and --cuesmith-bin are required unless --self-test is used")
    seeds = args.seed if args.seed else [341216]
    return run_random(args, seeds=seeds)


if __name__ == "__main__":
    raise SystemExit(main())
